#!/usr/bin/env bash
# Rolling deploy of one image tag to the app Auto Scaling group, with rollback.
#
#   rolling-deploy.sh <new-tag>
#
# How it works: every EC2 instance reads SSM parameter $TAG_PARAM at boot and runs
# <ECR repo>:<tag>. So a deploy = write the new tag, then an ASG instance refresh
# replaces the instances one at a time (drain one target before replacement to respect the vCPU quota),
# each new one must pass the ALB /healthz check before the next is replaced.
# If the refresh fails, times out, or the site is not healthy afterwards:
# write the old tag back and refresh again (rollback), then exit 1.
#
# Env: AWS_REGION, ASG_NAME, TAG_PARAM, SITE_URL (https://host, no slash)
#      REFRESH_TIMEOUT_SEC (default 1800), INSTANCE_WARMUP_SEC (default 60)
set -euo pipefail

NEW_TAG="${1:?usage: rolling-deploy.sh <new-tag>}"
: "${AWS_REGION:?}" "${ASG_NAME:?}" "${TAG_PARAM:?}" "${SITE_URL:?}"
TIMEOUT_SEC="${REFRESH_TIMEOUT_SEC:-1800}"
WARMUP_SEC="${INSTANCE_WARMUP_SEC:-60}"
export AWS_DEFAULT_REGION="$AWS_REGION"
TARGET_GROUP_ARN=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" \
  --query "AutoScalingGroups[0].TargetGroupARNs[0]" --output text)

log() { echo "[$(date -u +%H:%M:%S)] $*"; }

get_tag() { aws ssm get-parameter --name "$TAG_PARAM" --query Parameter.Value --output text; }
put_tag() { aws ssm put-parameter --name "$TAG_PARAM" --value "$1" --type String --overwrite >/dev/null; }

active_refresh() {
  aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$ASG_NAME" --max-records 5 \
    --query "InstanceRefreshes[?Status=='Pending' || Status=='InProgress' || Status=='Cancelling'] | [0].InstanceRefreshId" \
    --output text
}

wait_no_active_refresh() {
  local id
  for _ in $(seq 1 60); do
    id=$(active_refresh)
    [[ "$id" == "None" || -z "$id" ]] && return 0
    log "waiting for refresh $id to stop"
    sleep 10
  done
  return 1
}

# Returns 0 when the refresh ends Successful.
refresh() {
  local id deadline status pct desired healthy_pct
  desired=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" --query "AutoScalingGroups[0].DesiredCapacity" --output text)
  # Desired capacity is 2..4. Keep all but one serving and never require a spare instance.
  ((desired >= 2 && desired <= 4)) || return 1
  healthy_pct=$((100 * (desired - 1) / desired))
  id=$(aws autoscaling start-instance-refresh --auto-scaling-group-name "$ASG_NAME" \
    --preferences "{\"MinHealthyPercentage\":$healthy_pct,\"MaxHealthyPercentage\":100,\"InstanceWarmup\":$WARMUP_SEC,\"AutoRollback\":false}" \
    --query InstanceRefreshId --output text)
  log "instance refresh $id started"
  deadline=$((SECONDS + TIMEOUT_SEC))
  while :; do
    read -r status pct < <(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$ASG_NAME" \
      --instance-refresh-ids "$id" --query 'InstanceRefreshes[0].[Status,PercentageComplete]' --output text)
    log "refresh $status ${pct}%"
    case "$status" in
      Successful) return 0 ;;
      Failed | Cancelled | RollbackSuccessful | RollbackFailed) return 1 ;;
    esac
    if ((SECONDS > deadline)); then
      log "refresh took longer than ${TIMEOUT_SEC}s: cancelling"
      aws autoscaling cancel-instance-refresh --auto-scaling-group-name "$ASG_NAME" >/dev/null || true
      wait_no_active_refresh || true
      return 1
    fi
    sleep 30
  done
}

# All ALB targets healthy, then /healthz and /readyz answer 200 ten times in a row.
site_healthy() {
  local desired healthy
  desired=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" \
    --query 'AutoScalingGroups[0].DesiredCapacity' --output text)
  for _ in $(seq 1 20); do
    healthy=$(aws elbv2 describe-target-health --target-group-arn "$TARGET_GROUP_ARN" \
      --query "length(TargetHealthDescriptions[?TargetHealth.State=='healthy'])" --output text)
    log "healthy targets $healthy / $desired"
    ((healthy >= desired)) && break
    sleep 15
  done
  ((healthy >= desired)) || return 1
  for i in $(seq 1 10); do
    for path in /healthz /readyz; do
      if ! curl -fsS -o /dev/null --max-time 15 "$SITE_URL$path"; then
        log "$path failed on try $i"
        return 1
      fi
    done
    sleep 2
  done
  log "site healthy: /healthz and /readyz 200 x10"
}

OLD_TAG=$(get_tag)
log "current tag: $OLD_TAG, new tag: $NEW_TAG"
if [[ "$OLD_TAG" == "$NEW_TAG" ]]; then
  log "already selected $NEW_TAG: verifying live targets"
  site_healthy || exit 1
  exit 0
fi
if ! wait_no_active_refresh; then
  echo "::error::another instance refresh is still running; deploy not started" >&2
  exit 1
fi

put_tag "$NEW_TAG"
if refresh && site_healthy; then
  log "DEPLOYED $NEW_TAG"
  echo "deployed_tag=$NEW_TAG" >>"${GITHUB_OUTPUT:-/dev/null}"
  exit 0
fi

echo "::error::deploy of $NEW_TAG failed: rolling back to $OLD_TAG" >&2
wait_no_active_refresh || true
put_tag "$OLD_TAG"
if refresh && site_healthy; then
  log "ROLLED BACK to $OLD_TAG"
else
  echo "::error::rollback to $OLD_TAG did not finish cleanly: check the ASG in the console" >&2
fi
exit 1
