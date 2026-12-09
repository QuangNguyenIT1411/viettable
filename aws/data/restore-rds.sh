#!/bin/sh
# Thay du lieu trong 5 schema cua ung dung bang du lieu tu file pg_dump --data-only.
# Chay trong container postgres (co psql/pg_restore), bien moi truong: PGHOST PGUSER PGPASSWORD PGDATABASE
# (+ PGSSLMODE). Tham so 1: duong dan file .dump.
# Giu nguyen: __EFMigrationsHistory (cau truc da co tu migration) va identity."CloudDataProtectionKeys"
# (khoa cookie rieng cua moi moi truong).
# Ca qua trinh chay trong 1 transaction: loi o dau thi khong doi gi.
set -eu
DUMP=$1

{
  echo "SET session_replication_role = replica;"  # tat kiem tra khoa ngoai trong luc nap
  psql -At -v ON_ERROR_STOP=1 <<'SQL'
select 'TRUNCATE TABLE ' || string_agg(format('%I.%I', schemaname, tablename), ', ') || ' RESTART IDENTITY CASCADE;'
from pg_tables
where schemaname in ('catalog', 'orders', 'customers', 'identity', 'billing')
  and tablename not in ('__EFMigrationsHistory', 'CloudDataProtectionKeys');
SQL
  pg_restore --data-only --no-owner --no-privileges -f - "$DUMP" | grep -v '^SET transaction_timeout'
} | psql -v ON_ERROR_STOP=1 --single-transaction -q -o /dev/null

# Dem nhanh vai bang de doi chieu.
psql -At <<'SQL'
select 'branches', count(*) from catalog."Branches"
union all select 'dishes', count(*) from catalog."Dishes"
union all select 'employees', count(*) from identity."Employees"
union all select 'customers', count(*) from identity."Customers"
union all select 'reservations', count(*) from customers."Reservations"
union all select 'orders', count(*) from orders."Orders";
SQL
