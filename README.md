# K3s single-node air-gap

Dựng **một node K3s** trên VM Ubuntu amd64 mới chạy systemd. Dùng containerd, SQLite, Flannel và CoreDNS đi kèm K3s; tắt Traefik, ServiceLB, local storage và metrics-server. Không cài workload, Cilium hay CAPI. Không hỗ trợ nâng cấp tại chỗ.

## Chuẩn bị

- VM có IPv4 default route nội bộ (không cần ra Internet), đã tắt swap, có `iproute2`, `iptables` và `kmod`. Nếu cần tải artifact qua HTTPS, cài `curl` từ nguồn Ubuntu nội bộ.
- DNS mặc định lấy từ cấu hình resolver của VM; nếu dùng DNS stub, IPv6 hoặc cần chỉ định riêng, đặt `RESOLV_CONF_FILE` trỏ đến file có các dòng `nameserver` với địa chỉ IPv4 **nội bộ**. Script không dùng DNS công cộng làm dự phòng.
- Chọn K3s **v1.30 trở lên**. Chuẩn bị `k3s`, `k3s-airgap-images-amd64.tar` và `sha256sum-amd64.txt` **cùng phiên bản** từ nguồn nội bộ tin cậy. Giữ nguyên tên trong bảng checksum; nếu binary tên `k3s-amd64`, đặt `K3S_BINARY_NAME=k3s-amd64`.
- Chuyển repo vào VM qua GitLab nội bộ hoặc kênh được duyệt. Đặt quy tắc mạng chỉ cho phép các đích nội bộ cần thiết; script không thay đổi firewall hoặc DNS.

## Cài đặt

```sh
cp .env.example .env
# Điền K3S_VERSION và HARBOR_HOST trong .env, sau đó chạy:
sudo ./install.sh
```

- **Artifact:** để trong `./artifacts/`, đặt `ARTIFACT_DIR` bằng đường dẫn tuyệt đối, hoặc đặt `ARTIFACT_BASE_URL` trỏ tới thư mục HTTPS nội bộ phục vụ trực tiếp ba file. Với GitLab Generic Package Registry, dùng `GITLAB_TOKEN_FILE` nếu cần; sử dụng `ARTIFACT_CA_FILE` nếu máy chưa tin cậy CA của nguồn tải. Script không theo redirect.
- **Harbor:** `HARBOR_HOST` nhận `hostname[:port]`; mặc định HTTPS. Đặt `HARBOR_CA_FILE` cho CA nội bộ, `HARBOR_AUTH_FILE` trỏ đến file một dòng `username:password` của tài khoản chỉ đọc nếu cần. Không commit các file này. HTTP chỉ dùng khi không có thông tin đăng nhập.
- Image core được nạp từ tar. Với Harbor cần đăng nhập, dùng trực tiếp `HARBOR_HOST/project/image:tag`. Wildcard mirror trỏ về Harbor, tắt fallback về endpoint mặc định; không dựa vào wildcard để kế thừa thông tin đăng nhập. `HARBOR_MIRROR_PROJECT` thêm tiền tố project khi mirror image. Không dùng Harbor proxy cache phụ thuộc Internet.

Script chỉ thành công khi API `/readyz` trả về OK và **đúng một node** báo `Ready`. Kiểm tra lại bằng `sudo k3s kubectl get nodes`; xem lỗi bằng `sudo journalctl -u k3s -n 100 --no-pager`. Script không ghi đè bản K3s đã có; nếu cài dở, kiểm tra log trước khi xử lý hoặc dựng lại VM.
