#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
pid=
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT
mkdir "$tmp/logs"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -addext subjectAltName=IP:127.0.0.1,DNS:opensearch.example.com -keyout "$tmp/test.key" -out "$tmp/test.crt" 2>/dev/null
cat >"$tmp/nginx.conf" <<'CONF'
daemon off;
pid nginx.pid;
error_log stderr;
events {}
http {
    access_log off;
    client_body_temp_path body;
    proxy_temp_path proxy;
    fastcgi_temp_path fastcgi;
    uwsgi_temp_path uwsgi;
    scgi_temp_path scgi;
    # Match the configured proxy name locally without requiring VPC DNS.
    upstream opensearch.example.com {
        server 127.0.0.1:18444;
    }
    server {
        listen 127.0.0.1:18444 ssl;
        ssl_certificate test.crt;
        ssl_certificate_key test.key;
        return 200 "$request_method $host $ssl_server_name $request_uri";
    }
    include dashboards.conf;
}
CONF
# Bind only to loopback. Keep the production routing and TLS policies.
sed -e 's/listen 443 /listen 127.0.0.1:18443 /' \
    -e 's|/etc/pki/nginx/dashboard\.|test.|g' \
    -e 's|/etc/pki/tls/certs/ca-bundle.crt|test.crt|' \
    nginx/dashboards.conf >"$tmp/dashboards.conf"
args=(-p "$tmp/" -e stderr -c "$tmp/nginx.conf")
nginx "${args[@]}" -t
nginx "${args[@]}" &
pid=$!
request() {
  curl --noproxy '*' --cacert "$tmp/test.crt" --max-time 4 -sS "$@"
}
base=https://127.0.0.1:18443
[[ $(request --retry 4 --retry-connrefused --retry-delay 1 -f "$base/health") == ok ]]
for path in / /_dashboards; do
  [[ $(request -o /dev/null -w '%{http_code} %{redirect_url}' "$base$path") == '302 https://opensearch.example.com/_dashboards/' ]]
done
[[ $(request -o /dev/null -w '%{http_code}' "$base/_cluster/health") == 404 ]]
acs='/_dashboards/_opendistro/_security/saml/acs?test=a%2Fb&flow=sp'
response=$(request -f --data 'SAMLResponse=fixture' "$base$acs")
[[ "$response" == "POST opensearch.example.com opensearch.example.com $acs" ]]
echo "Health, redirects, restricted paths and upstream HTTPS forwarding passed"
