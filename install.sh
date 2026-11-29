#!/bin/bash
set +x
set -euo pipefail
umask 077

fail() { printf 'Lỗi: %s\n' "$*" >&2; exit 1; }
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
PATH=/usr/sbin:/usr/bin:/sbin:/bin

# Read literal KEY=VALUE, never execute the .env file. Exported values win.
if [[ -f $repo/.env ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
        case "$line" in ''|\#*) continue ;; esac
        [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || fail '.env cần dòng KEY=VALUE, không dùng cú pháp shell.'
        key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
        case "$key" in
            K3S_VERSION|K3S_BINARY_NAME|RESOLV_CONF_FILE|ARTIFACT_DIR|ARTIFACT_BASE_URL|ARTIFACT_CA_FILE|GITLAB_TOKEN_FILE|HARBOR_HOST|HARBOR_SCHEME|HARBOR_MIRROR_PROJECT|HARBOR_CA_FILE|HARBOR_AUTH_FILE) ;;
            *) fail "Biến không hỗ trợ: $key" ;;
        esac
        [[ -v $key ]] || printf -v "$key" '%s' "$value"
    done < "$repo/.env"
fi

[[ $EUID == 0 ]] || fail 'Chạy sudo ./install.sh trên VM đích.'
[[ $(uname -m) == x86_64 && -d /run/systemd/system ]] && grep -qx 'ID=ubuntu' /etc/os-release ||
    fail 'Cần VM Ubuntu amd64 chạy systemd.'
for cmd in ip iptables modprobe flock; do
    command -v "$cmd" >/dev/null || fail "Thiếu $cmd; cài từ nguồn Ubuntu nội bộ trước."
done
version=${K3S_VERSION:-}
[[ $version =~ ^v1\.([0-9]{2,3})\.[0-9]+\+k3s[0-9]+$ ]] || fail 'Đặt K3S_VERSION theo bản K3s nội bộ, dạng v1.X.Y+k3sN.'
(( 10#${BASH_REMATCH[1]} >= 30 )) || fail 'Cần K3s v1.30 trở lên để dùng cấu hình mirror này.'
binary=${K3S_BINARY_NAME:-k3s}
[[ $binary == k3s || $binary == k3s-amd64 ]] || fail 'K3S_BINARY_NAME chỉ nhận k3s hoặc k3s-amd64.'

host_pattern='[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?(:[0-9]{1,5})?'
harbor=${HARBOR_HOST:-} scheme=${HARBOR_SCHEME:-https} project=${HARBOR_MIRROR_PROJECT:-}
[[ $harbor =~ ^$host_pattern$ && $harbor != *..* ]] || fail 'HARBOR_HOST phải là hostname[:port], không kèm scheme hoặc path.'
[[ $harbor == *.* || $harbor == *:* ]] || fail 'HARBOR_HOST cần tên miền đầy đủ hoặc có port.'
[[ $scheme == https || $scheme == http ]] || fail 'HARBOR_SCHEME chỉ nhận https hoặc http.'
[[ -z $project || $project =~ ^[a-z0-9][a-z0-9._-]*$ ]] || fail 'HARBOR_MIRROR_PROJECT không hợp lệ.'
if [[ $scheme == http && ( -n ${HARBOR_CA_FILE:-} || -n ${HARBOR_AUTH_FILE:-} ) ]]; then
    fail 'Không gửi thông tin đăng nhập qua HTTP; dùng Harbor HTTPS.'
fi

exec 9>/run/k3s-single-node-airgap.lock
flock -n 9 || fail 'Đã có tiến trình cài đặt khác đang chạy.'
for unit in k3s.service k3s-agent.service; do
    [[ $(systemctl show -p LoadState --value "$unit") == not-found ]] || fail "Không ghi đè $unit đã tồn tại."
done
for path in /etc/rancher/k3s /var/lib/rancher/k3s /usr/local/bin/k3s; do
    [[ ! -e $path && ! -L $path ]] || fail "Không ghi đè $path; chỉ cài trên VM mới."
done
[[ -z $(swapon --show=NAME --noheadings) ]] || fail 'Tắt swap trên VM trước khi cài.'
[[ -n $(ip -4 route show default) ]] || fail 'VM cần IPv4 default route; không cần route ra Internet.'

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
resolv=${RESOLV_CONF_FILE:-/run/systemd/resolve/resolv.conf}
if [[ -z ${RESOLV_CONF_FILE:-} && ! -r $resolv ]]; then resolv=/etc/resolv.conf; fi
# Set an explicit usable resolver file so K3s never generates its public DNS fallback.
awk '$1 == "nameserver" {
    n = split($2, a, /\./)
    if (n != 4) exit 1
    for (i = 1; i <= 4; i++) if (a[i] !~ /^[0-9]+$/ || a[i] > 255) exit 1
    if (a[1] == 0 || a[1] == 127 || a[1] >= 224 || (a[1] == 169 && a[2] == 254)) exit 1
    print "nameserver " $2
    count++
} END { if (!count) exit 1 }' "$resolv" > "$tmp/resolv.conf" ||
    fail 'Đặt RESOLV_CONF_FILE trỏ tới file chỉ chứa DNS IPv4 nội bộ, không dùng DNS stub.'
archive=k3s-airgap-images-amd64.tar
manifest=sha256sum-amd64.txt
if [[ -n ${ARTIFACT_BASE_URL:-} ]]; then
    command -v curl >/dev/null || fail 'Cần curl từ nguồn Ubuntu nội bộ để tải artifact.'
    [[ -z ${ARTIFACT_DIR:-} ]] || fail 'Chọn ARTIFACT_DIR hoặc ARTIFACT_BASE_URL, không dùng cả hai.'
    url=${ARTIFACT_BASE_URL%/}
    [[ $url =~ ^https://$host_pattern(/[a-zA-Z0-9._/+%~-]+)?$ ]] || fail 'ARTIFACT_BASE_URL phải là URL HTTPS nội bộ, không kèm credential hoặc query.'
    args=(--disable --silent --show-error --fail --globoff --proto '=https' --noproxy '*' --connect-timeout 15 --max-time 900)
    if [[ -n ${ARTIFACT_CA_FILE:-} ]]; then args+=(--cacert "$ARTIFACT_CA_FILE"); fi
    if [[ -n ${GITLAB_TOKEN_FILE:-} ]]; then
        token=$(<"$GITLAB_TOKEN_FILE")
        [[ $token =~ ^[a-zA-Z0-9._~-]+$ ]] || fail 'File GitLab token không hợp lệ.'
        printf 'PRIVATE-TOKEN: %s\n' "$token" > "$tmp/gitlab-header"
        unset token
        args+=(--header "@$tmp/gitlab-header")
    fi
    for file in "$binary" "$archive" "$manifest"; do
        code=$(curl "${args[@]}" --output "$tmp/$file" --write-out '%{http_code}' -- "$url/$file") || fail "Tải $file thất bại."
        [[ $code == 200 ]] || fail "Nguồn nội bộ trả HTTP $code cho $file; không theo redirect."
    done
else
    for file in "$binary" "$archive" "$manifest"; do
        install -m 0600 -- "${ARTIFACT_DIR:-$repo/artifacts}/$file" "$tmp/$file"
    done
fi

# Only check the two expected filenames; do not accept manifest paths.
for file in "$binary" "$archive"; do
    hash=$(awk -v f="$file" '$2 == f || $2 == "*" f { if (++n == 1) print $1 } END { if (n != 1) exit 1 }' "$tmp/$manifest") || fail "Manifest phải có đúng một SHA-256 cho $file."
    [[ $hash =~ ^[a-fA-F0-9]{64}$ ]] || fail "SHA-256 không hợp lệ cho $file."
    (cd "$tmp"; printf '%s  %s\n' "${hash,,}" "$file" | sha256sum --check --status) || fail "Sai SHA-256: $file"
done
[[ -s $tmp/$archive ]] && tar -tf "$tmp/$archive" >/dev/null || fail 'Image archive rỗng hoặc không đọc được.'
chmod 0700 "$tmp/$binary"
version_output=$(env -i PATH=/usr/bin:/bin "$tmp/$binary" --version)
[[ $version_output == "k3s version $version "* ]] || fail 'Phiên bản binary không khớp K3S_VERSION.'

# Harbor direct pulls are unchanged; optional rewrite applies only to mirrors.
sed -e "s|@HARBOR_HOST@|$harbor|g" -e "s|@HARBOR_SCHEME@|$scheme|g" \
    "$repo/templates/registries.yaml.tpl" > "$tmp/registries.yaml"
if [[ -n $project ]]; then
    printf '    rewrite:\n      "^(.+)$": "%s/$1"\n' "$project" >> "$tmp/registries.yaml"
fi
if [[ -n ${HARBOR_CA_FILE:-} || -n ${HARBOR_AUTH_FILE:-} ]]; then
    printf 'configs:\n  "%s":\n' "$harbor" >> "$tmp/registries.yaml"
    if [[ -n ${HARBOR_CA_FILE:-} ]]; then
        install -m 0600 -- "$HARBOR_CA_FILE" "$tmp/harbor-ca.crt"
        printf '    tls:\n      ca_file: /etc/rancher/k3s/harbor-ca.crt\n' >> "$tmp/registries.yaml"
    fi
    if [[ -n ${HARBOR_AUTH_FILE:-} ]]; then
        auth=$(<"$HARBOR_AUTH_FILE")
        [[ $auth == ?*:?* && $auth != *[[:cntrl:]]* ]] || fail 'HARBOR_AUTH_FILE phải chứa một dòng username:password.'
        printf '    auth:\n      auth: "%s"\n' "$(printf '%s' "$auth" | base64 -w0)" >> "$tmp/registries.yaml"
        unset auth
    fi
fi

install -d -m 0700 /etc/rancher/k3s /var/lib/rancher/k3s/agent/images
install -m 0755 "$tmp/$binary" /usr/local/bin/k3s
install -m 0600 "$tmp/$archive" "/var/lib/rancher/k3s/agent/images/$archive"
install -m 0600 "$repo/templates/config.yaml.tpl" /etc/rancher/k3s/config.yaml
install -m 0600 "$tmp/registries.yaml" /etc/rancher/k3s/registries.yaml
install -m 0600 "$tmp/resolv.conf" /etc/rancher/k3s/resolv.conf
if [[ -f $tmp/harbor-ca.crt ]]; then
    install -m 0600 "$tmp/harbor-ca.crt" /etc/rancher/k3s/harbor-ca.crt
fi
install -m 0644 /dev/stdin /etc/systemd/system/k3s.service <<'UNIT'
[Unit]
Description=K3s single-node server
Wants=network-online.target
After=network-online.target

[Service]
Type=notify
Delegate=yes
KillMode=process
TasksMax=infinity
LimitNOFILE=1048576
TimeoutStartSec=10min
Restart=on-failure
RestartSec=5s
ExecStartPre=-/sbin/modprobe br_netfilter
ExecStartPre=-/sbin/modprobe overlay
ExecStart=/usr/local/bin/k3s server --config /etc/rancher/k3s/config.yaml

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable k3s.service
systemctl start --no-block k3s.service
printf 'Đang chờ K3s import image và node Ready…\n'
kubectl=(env -i PATH=/usr/bin:/bin /usr/local/bin/k3s kubectl --kubeconfig /etc/rancher/k3s/k3s.yaml --request-timeout=5s)
deadline=$((SECONDS + 600))
while (( SECONDS < deadline )); do
    if systemctl is-active --quiet k3s.service &&
        "${kubectl[@]}" get --raw=/readyz >/dev/null 2>&1 &&
        nodes=$("${kubectl[@]}" get nodes -o 'jsonpath={range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null) &&
        [[ $nodes =~ ^[^[:space:]]+\ True$ ]]; then
        "${kubectl[@]}" get nodes
        exit 0
    fi
    sleep 3
done
fail 'Không thấy đúng một node Ready. Xem sudo journalctl -u k3s -n 100 --no-pager.'
