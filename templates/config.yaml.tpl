# Single-server K3s: SQLite, Flannel and CoreDNS.
write-kubeconfig-mode: '0600'
private-registry: /etc/rancher/k3s/registries.yaml
disable-default-registry-endpoint: true
resolv-conf: /etc/rancher/k3s/resolv.conf
disable:
  - traefik
  - servicelb
  - local-storage
  - metrics-server
