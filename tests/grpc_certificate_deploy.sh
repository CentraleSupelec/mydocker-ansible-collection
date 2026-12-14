#!/usr/bin/env bash
set -euo pipefail

if [[ ! -f /.dockerenv || -e /etc/docker-api ]]; then
    printf '%s\n' 'Run this test in an empty disposable Docker container.' >&2
    exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$tmp/ansible_collections/centralesupelec" "$tmp/web/tls" /etc/docker-api
ln -s "$root" "$tmp/ansible_collections/centralesupelec/mydocker"
export ANSIBLE_COLLECTIONS_PATH="$tmp${ANSIBLE_COLLECTIONS_PATH:+:$ANSIBLE_COLLECTIONS_PATH}"
export ANSIBLE_NOCOLOR=1

for identity in client server; do
    openssl genpkey -algorithm RSA -out "$tmp/$identity.key" 2>/dev/null
    for version in old new; do
        openssl req -x509 -new -key "$tmp/$identity.key" -subj "/CN=$version-$identity.invalid" \
            -days 400 -out "$tmp/$version-$identity.pem" 2>/dev/null
    done
done

cp "$tmp/client.key" "$tmp/web/tls/client.key"
cp "$tmp/server.key" /etc/docker-api/server.key
cp "$tmp/new-client.pem" "$tmp/web/tls/client.crt"
cp "$tmp/old-server.pem" /etc/docker-api/server.cert
touch -t 202001010000 "$tmp/web/tls/client.key"
original_time=$(stat -c %Y "$tmp/web/tls/client.key")

cat > "$tmp/probe.yml" <<EOF
- hosts: localhost
  connection: local
  vars:
    web_back_config_location: "$tmp/web"
    web_back_tls_client_certificate: "{{ lookup('ansible.builtin.file', '$tmp/new-client.pem') }}"
    web_back_tls_ca: "{{ lookup('ansible.builtin.file', '$tmp/old-client.pem') }}"
    grpc_server_cert: "{{ lookup('ansible.builtin.file', '$tmp/new-server.pem') }}"
    grpc_ca: "{{ lookup('ansible.builtin.file', '$tmp/old-server.pem') }}"
  roles:
    - centralesupelec.mydocker.docker_api
    - centralesupelec.mydocker.web
EOF

ansible-playbook "$tmp/probe.yml" --tags grpc_certificates > "$tmp/apply.log" 2>&1 || {
    cat "$tmp/apply.log"
    exit 1
}
if grep -Eq 'Restart service Thuv|Enable and start Thuv docker API service' "$tmp/apply.log"; then
    cat "$tmp/apply.log"
    exit 1
fi
check_certificate() {
    cmp <(openssl x509 -in "$1" -outform DER) <(openssl x509 -in "$2" -outform DER)
}
check_certificate "$tmp/new-server.pem" /etc/docker-api/server.cert
check_certificate "$tmp/new-client.pem" "$tmp/web/tls/client.crt"
check_certificate "$tmp/old-server.pem" /etc/docker-api/ca.cert
check_certificate "$tmp/old-client.pem" "$tmp/web/tls/ca.crt"
cmp "$tmp/client.key" "$tmp/web/tls/client.key"
cmp "$tmp/server.key" /etc/docker-api/server.key
test "$(stat -c %Y "$tmp/web/tls/client.key")" -gt "$original_time"
printf '%s\n' 'Real deployments updated both peers and retried the web reload signal without replacing either key or restarting services'
