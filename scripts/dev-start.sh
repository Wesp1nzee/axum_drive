#!/bin/bash

echo "🔧 Starting development environment with HTTPS..."

if [ ! -f "certs/dev/server.crt" ]; then
    echo "📜 Generating development certificates..."
    ./scripts/generate-dev-certs.sh
fi

if [ ! -f "certs/dev/dhparam.pem" ]; then
    echo "🔐 Generating DH parameters..."
    openssl dhparam -out certs/dev/dhparam.pem 2048
fi

export CERT_ENV=dev

docker-compose up --build

echo "🚀 Application is running at:"
echo "   HTTP:  http://localhost"
echo "   HTTPS: https://localhost"