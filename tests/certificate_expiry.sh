#!/usr/bin/env bash
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/ansible_collections/centralesupelec"
root=$(cd "$(dirname "$0")/.." && pwd)
ln -s "$root" "$tmp/ansible_collections/centralesupelec/mydocker"
export ANSIBLE_COLLECTIONS_PATH="$tmp${ANSIBLE_COLLECTIONS_PATH:+:$ANSIBLE_COLLECTIONS_PATH}"
export ANSIBLE_NOCOLOR=1

for days in 10 40 400; do
    openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=test.invalid -days "$days" \
        -keyout "$tmp/key-$days.pem" -out "$tmp/$days.pem" 2>/dev/null
done

cat > "$tmp/inventory.yml" <<EOF
all:
  vars:
    ansible_connection: local
    ansible_become: false
    caddy_server: true
    caddy_cert_file_source_path: "$tmp/selected.pem"
    caddy_cert_file_target_path: /proxy/certificate.pem
    web_back_config_location: "$tmp/web"
    web_back_tls_client_certificate: "{{ lookup('ansible.builtin.file', '$tmp/selected.pem') }}"
    web_back_tls_ca: "{{ lookup('ansible.builtin.file', '$tmp/400.pem') }}"
    grpc_server_cert: "{{ lookup('ansible.builtin.file', '$tmp/selected.pem') }}"
    grpc_ca: "{{ lookup('ansible.builtin.file', '$tmp/400.pem') }}"
  children:
    docker_swarm_manager:
      hosts:
        fixture:
EOF

run_check() {
    local expected=$1 message=$2 status=0
    shift 2
    ansible-playbook -i "$tmp/inventory.yml" "$tmp/play.yml" --tags certificate_expiry \
        "$@" > "$tmp/run.log" 2>&1 || status=$?
    if [[ $status != "$expected" ]] || { [[ -n $message ]] && ! grep -Fq "$message" "$tmp/run.log"; }; then
        cat "$tmp/run.log"
        printf 'Expected exit %s and diagnostic %s, got exit %s\n' "$expected" "$message" "$status" >&2
        exit 1
    fi
    if [[ -z $message ]] && grep -Fq 'WARNING: Certificate' "$tmp/run.log"; then
        cat "$tmp/run.log"
        exit 1
    fi
}

for role in docker_swarm docker_api web; do
    cat > "$tmp/play.yml" <<EOF
- hosts: fixture
  gather_facts: false
  roles:
    - centralesupelec.mydocker.$role
EOF
    case $role in
        docker_swarm) path=$tmp/selected.pem ;;
        docker_api) path=/etc/docker-api/server.cert ;;
        web) path=$tmp/web/tls/client.crt ;;
    esac
    for days in 10 40 400; do
        cp "$tmp/$days.pem" "$tmp/selected.pem"
        case $days in
            10) run_check 2 "Certificate on fixture: $path expires" ;;
            40) run_check 0 "WARNING: Certificate on fixture: $path expires" ;;
            400) run_check 0 '' ;;
        esac
        printf '%s: %s-day certificate behaved as expected\n' "$role" "$days"
    done
done

cat "$tmp/400.pem" "$tmp/10.pem" > "$tmp/selected.pem"
run_check 2 "Certificate on fixture: $path (certificate 2) expires"
run_check 0 "WARNING: Certificate on fixture: $path (certificate 2) expires" \
    -e certificate_expiry_fail_days=5
run_check 0 '' --skip-tags certificate_expiry
printf '%s\n' 'PEM bundle, configured threshold and explicit skip behaved as expected'

mkdir -p "$tmp/web/tls"
cp "$tmp/key-400.pem" "$tmp/web/tls/client.key"
cp "$tmp/400.pem" "$tmp/selected.pem"
ansible-playbook -i "$tmp/inventory.yml" "$tmp/play.yml" --tags grpc_certificates --check > "$tmp/run.log" 2>&1 || {
    cat "$tmp/run.log"
    exit 1
}
if grep -Fq 'Restart service Thuv' "$tmp/run.log"; then
    cat "$tmp/run.log"
    exit 1
fi
cp "$tmp/40.pem" "$tmp/selected.pem"
status=0
ansible-playbook -i "$tmp/inventory.yml" "$tmp/play.yml" --tags grpc_certificates \
    --skip-tags certificate_expiry --check > "$tmp/run.log" 2>&1 || status=$?
if [[ $status != 2 ]] || ! grep -Fq 'could not be matched to the installed identity key' "$tmp/run.log"; then
    cat "$tmp/run.log"
    exit 1
fi
printf '%s\n' 'Certificate-only deployment excludes service restart and checks the retained key even with the expiry tag skipped'
