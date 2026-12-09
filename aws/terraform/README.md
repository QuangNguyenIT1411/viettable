# Terraform — hạ tầng VietTable trên AWS

Toàn bộ hạ tầng ở thư mục này, tạo và xoá bằng Terraform. Vùng: `ap-southeast-2` (Sydney).

Tài khoản là tài khoản lab của trường (nằm trong AWS Organization). Chính sách tổ chức (SCP)
chặn mọi vùng khác: thử 09/12/2026, `ec2:DescribeAvailabilityZones` bị "explicit deny" ở
ap-southeast-1, us-east-1, us-west-2, ap-northeast-1, eu-north-1; chỉ ap-southeast-2 được phép.

## Tài nguyên tạo ra

| File | Tài nguyên |
|---|---|
| `network.tf` | VPC `10.20.0.0/16`, 2 subnet public + 2 subnet private ở 2 AZ, Internet Gateway, bảng định tuyến. Không NAT Gateway |
| `security.tf` | 4 Security Group chia lớp: ALB (80/443 từ Internet) → EC2 (8080 chỉ từ ALB) → RDS (5432) / Redis (6379) chỉ từ EC2. Không mở SSH |
| `data.tf` | RDS PostgreSQL 16 `db.t4g.micro` (mật khẩu do RDS tự tạo, giữ trong Secrets Manager), ElastiCache Redis 7.1 có mã hoá đường truyền |
| `storage.tf` | ECR `viettable` (quét lỗ hổng khi đẩy, giữ 10 image), S3 ảnh món. `cdn_enabled=true`: CloudFront, bucket chặn công khai, chỉ CloudFront đọc được. `cdn_enabled=false` (mặc định, vì tài khoản chưa được AWS xác minh để tạo CloudFront): ai cũng đọc được ảnh thẳng từ S3, không liệt kê, không ghi |
| `secrets.tf` | Secret `viettable/app` (khoá JWT + chứng chỉ DataProtection, giá trị nạp riêng), tham số SSM `/viettable/image-tag`, log group `/viettable/app` |
| `iam.tf` | Role cho EC2: SSM Session Manager, đọc ECR, đọc đúng 2 secret, đọc tham số image-tag, ghi/đọc bucket ảnh, ghi log |
| `alb.tf` | ALB + target group cổng 8080, kiểm tra `/healthz`, listener HTTP (và HTTPS khi bật) |
| `compute.tf` | Launch Template (Amazon Linux 2023, IMDSv2) + Auto Scaling Group 2–4 máy ở 2 AZ, thay máy hỏng theo health check ALB, rolling update, co giãn theo CPU 60% |
| `dns.tf` | Route 53 zone `viettable.quangwp.id.vn`, bản ghi trỏ về ALB, chứng chỉ ACM xác thực bằng DNS |
| `user-data.sh.tftpl` | Script khởi động EC2: cài Docker, đọc bí mật bằng IAM role, chạy container |

## Bí mật nằm ở đâu

- Mật khẩu DB: RDS tự tạo và giữ trong Secrets Manager (`manage_master_user_password`). Không có trong code hay state.
- Khoá JWT + chứng chỉ DataProtection: Terraform chỉ tạo secret rỗng; giá trị tạo trên máy rồi nạp bằng AWS CLI.
- EC2 đọc bí mật lúc khởi động bằng IAM role, ghi vào file env chỉ root đọc được (`/etc/viettable/*.env`).

## Thứ tự chạy

```powershell
cd aws\terraform
terraform init
terraform plan          # xem trước, không tạo gì
```

Lần tạo thật (Giai đoạn 6, phải được duyệt vì tốn tiền):

1. `terraform apply -target=aws_ecr_repository.app` → đẩy image đầu tiên lên ECR với tag `v1`.
2. Nạp giá trị secret `viettable/app`.
3. `terraform apply` → tạo phần còn lại (RDS mất ~10 phút).
4. Chạy migration 1 lần trên 1 máy qua SSM: `sudo /usr/local/bin/viettable-run migrate`.
5. Thêm 4 bản ghi NS (output `route53_name_servers`) cho `viettable` tại Cloudflare, chế độ DNS only.
6. `terraform apply -var https_enabled=true` → chứng chỉ ACM được xác thực, ALB có HTTPS.

Xoá toàn bộ sau khi chấm: `terraform destroy`.

## CI/CD (GitHub Actions)

`cicd.tf` tạo OIDC provider của GitHub và role `viettable-github-deploy`. Chỉ workflow chạy trên
branch `aws/deploy` của repo `QuangNguyenIT1411/viettable` mới dùng được role này. Role chỉ được: push vào
ECR `viettable`, đọc/ghi tham số `/viettable/image-tag`, bắt đầu/huỷ instance refresh của ASG `viettable-app`,
và xem trạng thái. GitHub không giữ access key nào.

1. `terraform apply` rồi lấy `terraform output github_deploy_role_arn`.
2. GitHub → Settings → Secrets and variables → Actions → **Variables**: `AWS_DEPLOY_ROLE_ARN` = ARN ở trên.
3. Push lên `aws/deploy` (đổi code trong `SelfRestaurant-master/src/**` ...) → workflow `.github/workflows/aws-deploy.yml`:
   test (CloudHost + contract) → build `Dockerfile.aws` → push ECR tag `git-<12 ký tự commit>` →
   `aws/ci/rolling-deploy.sh`: ghi tag mới, instance refresh (từng máy một, ALB /healthz), kiểm tra
   target healthy + `/healthz` `/readyz` 10 lần. Lỗi hoặc quá 30 phút → ghi lại tag cũ, refresh lần nữa (rollback), job báo đỏ.
4. Quay về bản cũ bằng tay: Actions → AWS deploy → Run workflow → `image_tag` = tag có sẵn trong ECR (vd `v2`).

Lưu ý: code cần migration DB mới thì máy mới không khởi động được (app từ chối khi thiếu migration) → pipeline tự rollback.
Chạy migration trước (`sudo /usr/local/bin/viettable-run migrate` qua SSM) rồi mới deploy.
