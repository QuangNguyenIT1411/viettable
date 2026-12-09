# VietTable trên AWS — Kiến trúc

Đề tài môn Điện toán đám mây: triển khai ứng dụng web nhà hàng VietTable trên AWS.
Thực hiện: 1 người. Hạn nộp: thứ Sáu 18/12/2026.

## 1. Sơ đồ

```mermaid
flowchart TB
  subgraph Users["Người dùng"]
    A["App Android (khách)"]
    W["Trình duyệt: web Bếp / Thu ngân / Admin"]
  end

  CF["Cloudflare DNS<br/>quangwp.id.vn<br/>(NS ủy quyền viettable.quangwp.id.vn)"]
  R53["Route 53<br/>hosted zone viettable.quangwp.id.vn"]
  ACM["ACM<br/>chứng chỉ HTTPS"]
  WAF["AWS WAF<br/>rate limit /auth"]
  GH["GitHub Actions"]
  ECR["ECR<br/>image viettable"]

  A --> R53
  W --> R53
  CF -. "NS" .-> R53
  R53 --> ALB

  subgraph VPC["VPC 10.20.0.0/16 — ap-southeast-2 (Sydney)"]
    subgraph PubA["Subnet public AZ-a"]
      EC2A["EC2 #1<br/>Docker: VietTable"]
    end
    subgraph PubB["Subnet public AZ-b"]
      EC2B["EC2 #2<br/>Docker: VietTable"]
    end
    ALB["Application Load Balancer<br/>HTTPS 443, health /healthz"]
    ASG["Auto Scaling Group<br/>min 2 / max 4, CPU 60%"]
    subgraph PrivA["Subnet private AZ-a / AZ-b"]
      RDS[("RDS PostgreSQL 16")]
      REDIS[("ElastiCache Redis<br/>SignalR backplane")]
    end
  end

  S3[("S3 ảnh món")]
  CDN["CloudFront<br/>phát ảnh"]
  SM["Secrets Manager<br/>chuỗi kết nối DB, khóa JWT"]
  CW["CloudWatch<br/>log, metric, alarm → SNS email"]
  BUD["AWS Budgets"]

  WAF --- ALB
  ACM --- ALB
  ALB --> EC2A
  ALB --> EC2B
  ASG -. "quản lý" .- EC2A
  ASG -. "quản lý" .- EC2B
  EC2A --> RDS
  EC2B --> RDS
  EC2A <--> REDIS
  EC2B <--> REDIS
  EC2A --> S3
  EC2B --> S3
  S3 --> CDN
  EC2A -. "IAM role" .-> SM
  EC2A -. "log" .-> CW
  GH --> ECR
  ECR --> EC2A
  ECR --> EC2B
```

## 2. Thành phần và lý do chọn

| Thành phần | Dịch vụ AWS | Vai trò | Ghi chú |
|---|---|---|---|
| Máy chạy app | EC2 (t3.micro) ×2, 2 AZ | Chạy container VietTable (backend + 3 web nhân viên) | Image từ `SelfRestaurant-master/Dockerfile.staff-preview` |
| Chia tải | Application Load Balancer | Nhận HTTPS, chia đều, kiểm tra `/healthz`, bỏ máy hỏng | Hỗ trợ WebSocket cho SignalR |
| Co giãn | Auto Scaling Group + Launch Template | Giữ tối thiểu 2 máy, CPU > 60% thì thêm máy | Thay máy hỏng tự động |
| Cơ sở dữ liệu | RDS PostgreSQL (db.t4g.micro) | Dữ liệu 5 module (Catalog, Orders, Customers, Identity, Billing) | Subnet private, sao lưu tự động 7 ngày |
| Realtime nhiều máy | ElastiCache Redis | Chuyển sự kiện SignalR giữa các EC2 | Thiếu nó: khách ở máy A không thấy cập nhật từ máy B |
| Ảnh món | S3 + CloudFront | Lưu và phát ảnh, mọi EC2 dùng chung | Hiện code chỉ có Local/Supabase → viết thêm S3 |
| Tên miền | Route 53 (zone `viettable.quangwp.id.vn`) | Trỏ tên miền về ALB | Ủy quyền từ Cloudflare bằng 4 bản ghi NS |
| HTTPS | ACM | Chứng chỉ miễn phí, tự gia hạn | Web nhân viên bắt buộc HTTPS mới đăng nhập được |
| Bí mật | Secrets Manager | Chuỗi kết nối DB, khóa JWT, chứng chỉ DataProtection | EC2 đọc qua IAM role, không có khóa trong code |
| Chống tấn công | WAF | Giới hạn tần suất đăng nhập, bộ luật AWS managed | Gắn vào ALB |
| Image | ECR | Kho Docker image | GitHub Actions đẩy lên |
| Giám sát | CloudWatch + SNS | Log container, CPU, lỗi 5xx, máy không khỏe → email | |
| Chi phí | AWS Budgets | Cảnh báo khi vượt ngưỡng | |
| Hạ tầng dạng mã | Terraform | Toàn bộ hạ tầng trong `aws/terraform/` | Tạo/xóa bằng 1 lệnh |

## 3. Quyết định thiết kế

1. **Không dùng NAT Gateway** (khoảng 32 USD/tháng). EC2 đặt ở subnet public để tải image từ ECR,
   nhưng Security Group chỉ nhận kết nối từ ALB. RDS và Redis ở subnet private, không ra Internet.
2. **Security Group chia lớp:** Internet → ALB (443) → EC2 (8080, chỉ từ SG của ALB) → RDS (5432) và Redis (6379), chỉ từ SG của EC2.
3. **Không mở SSH:** quản trị EC2 bằng SSM Session Manager.
4. **Tên miền:** giữ Cloudflare cho `quangwp.id.vn` (WordPress, đang bật Under Attack).
   Chỉ ủy quyền riêng `viettable.quangwp.id.vn` sang Route 53 bằng bản ghi NS, nên tên miền con này
   **không đi qua proxy Cloudflare** và không bị trang thử thách Under Attack chặn app Android.
5. **Dữ liệu riêng:** RDS mới, nạp dữ liệu mẫu bằng `Database__SeedProfile=Demo`. Không đụng Supabase và Vercel đang chạy.
6. **Migration:** chạy 1 lần bằng container với `Database__ApplyMigrations=true`. Máy chạy app để `false`
   (code từ chối khởi động nếu DB thiếu migration, tránh chạy bản code lệch DB).
7. **Thanh toán:** tắt SePay trên AWS (`Payments__SePay__Enabled=false`), demo thanh toán tại quầy do thu ngân xác nhận.
   Webhook SePay thật vẫn trỏ về hệ thống cũ.
8. **Khách hàng:** app Android, bản `release` build với `-PVIETTABLE_API_BASE_URL=https://viettable.quangwp.id.vn`.

## 4. Thay đổi code cần làm

| # | Việc | Lý do |
|---|---|---|
| 1 | Thêm `MediaStorage:Provider=S3` (lưu ảnh món lên S3, phát qua CloudFront) | Nhiều EC2 phải dùng chung ảnh |
| 2 | Thêm `Realtime:Provider=Redis` (SignalR Redis backplane) | Sự kiện bếp/thu ngân tới đủ mọi máy |
| 3 | Kiểm tra khóa DataProtection dùng chung giữa các máy | Cookie đăng nhập nhân viên tạo ở máy A phải đọc được ở máy B |
| 4 | Chứng chỉ CA của RDS trong image | Kết nối DB có TLS |

## 5. Chi phí ước tính (chạy ~10 ngày, Sydney)

Vùng Sydney vì tài khoản lab của trường chỉ cho phép `ap-southeast-2` (chính sách SCP của tổ chức).
Giá Sydney cao hơn Singapore một chút; con số dưới đây là ước lượng cũ, kiểm lại bằng AWS Pricing Calculator.

Số liệu ước lượng, cần kiểm lại bằng AWS Pricing Calculator trước khi tạo tài nguyên.
Tài khoản Free Tier cá nhân có tín dụng dùng thử; phần lớn chi phí dưới đây trừ vào tín dụng.

| Dịch vụ | Ước tính 10 ngày |
|---|---|
| ALB | ~6 USD |
| EC2 t3.micro ×2 | ~5 USD |
| RDS db.t4g.micro | ~4 USD |
| ElastiCache cache.t4g.micro | ~4 USD |
| WAF (1 ACL + vài luật) | ~2–3 USD |
| Route 53, Secrets Manager, S3, CloudFront, CloudWatch | ~1–2 USD |
| **Tổng** | **~20–25 USD** |

Sau khi chấm điểm: `terraform destroy` để xóa toàn bộ.
