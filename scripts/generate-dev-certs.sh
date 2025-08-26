#!/bin/bash
set -euo pipefail

mkdir -p certs/dev

if [ ! -f "certs/dev/server.key" ]; then
  echo "🔑 Generating RSA private key (2048 bits)..."
  openssl genrsa -out certs/dev/server.key 2048
  chmod 600 certs/dev/server.key
fi

cat > certs/dev/server.conf <<'EOF'
[req]
distinguished_name = req_distinguished_name
req_extensions = v3_req
prompt = no

[req_distinguished_name]
C = RU
ST = Moscow
L = Moscow
O = DevCompany
OU = IT Department
CN = localhost

[v3_req]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names
authorityKeyIdentifier=keyid,issuer
subjectKeyIdentifier=hash

[alt_names]
DNS.1 = localhost
DNS.2 = *.localhost
DNS.3 = app.local
DNS.4 = *.app.local
IP.1 = 127.0.0.1
IP.2 = ::1
EOF

echo "📜 Generating self-signed certificate (valid 365 days) with proper KU/EKU..."
openssl req -new -x509 -sha256 -key certs/dev/server.key -out certs/dev/server.crt -days 365 -config certs/dev/server.conf -extensions v3_req

cp certs/dev/server.crt certs/dev/fullchain.pem
chmod 644 certs/dev/server.crt certs/dev/fullchain.pem

if [ ! -f "certs/dev/dhparam.pem" ]; then
  echo "🔐 Generating DH parameters (this may take a while)..."
  openssl dhparam -out certs/dev/dhparam.pem 2048
fi

echo "✅ Dev certificates generated successfully!"
echo "📁 Files:"
echo "   certs/dev/server.key"
echo "   certs/dev/server.crt"
echo "   certs/dev/fullchain.pem"
echo "   certs/dev/dhparam.pem"