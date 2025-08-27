#!/bin/bash
set -euo pipefail

# scripts/deploy_and_ssl.sh 
# Usage: ./scripts/deploy_and_ssl.sh [prod]

ENVIRONMENT=${1:-prod}
COMPOSE_FILE="docker-compose.${ENVIRONMENT}.yml"
ENV_FILE=".env.${ENVIRONMENT}"

MAX_CHECKS=30
SLEEP_BETWEEN=2

echo "🚀 Deploy + SSL (env: ${ENVIRONMENT})"

if [ ! -f "${ENV_FILE}" ]; then
  echo "❌ Ошибка: ${ENV_FILE} не найден. Создайте его на основе .env.prod.example и заполните DOMAIN, EMAIL и т.д."
  exit 1
fi

if [ ! -f "${COMPOSE_FILE}" ]; then
  echo "❌ Ошибка: ${COMPOSE_FILE} не найден."
  exit 1
fi

DOMAIN=$(grep -E '^DOMAIN=' "${ENV_FILE}" | head -n1 | cut -d= -f2- || true)
EMAIL=$(grep -E '^EMAIL=' "${ENV_FILE}" | head -n1 | cut -d= -f2- || true)
STAGING=$(grep -E '^STAGING=' "${ENV_FILE}" | head -n1 | cut -d= -f2- || echo "false")

if [ -z "${DOMAIN}" ] || [ -z "${EMAIL}" ]; then
  echo "❌ Ошибка: в ${ENV_FILE} должны быть определены DOMAIN и EMAIL."
  exit 1
fi

WWW_DOMAIN="www.${DOMAIN}"
ROOT_DIR="$(pwd)"

echo "ℹ️  Domain: ${DOMAIN}"
echo "ℹ️  WWW:    ${WWW_DOMAIN}"
echo "ℹ️  Email:  ${EMAIL}"
if [ "${STAGING}" = "true" ]; then
  echo "⚠️  Используется STAGING=true (Let's Encrypt staging). Для production установите STAGING=false."
fi

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  DOCKER_COMPOSE_CMD="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  DOCKER_COMPOSE_CMD="docker-compose"
else
  echo "❌ Docker Compose не найден. Установите docker и docker compose."
  exit 1
fi

echo "ℹ️  Using: ${DOCKER_COMPOSE_CMD}"

WWW_DIR="${ROOT_DIR}/www/certbot"
mkdir -p "${WWW_DIR}/.well-known/acme-challenge"
mkdir -p "${ROOT_DIR}/certs"
mkdir -p "${ROOT_DIR}/static"
mkdir -p "${ROOT_DIR}/scripts"

if [ ! -f "${ROOT_DIR}/certs/dhparam.pem" ]; then
  echo "🔐 Генерируем dhparam (2048 бит) — может занять время..."
  openssl dhparam -out "${ROOT_DIR}/certs/dhparam.pem" 2048
  echo "✅ dhparam.pem создан."
fi

if [ -f "${ROOT_DIR}/certs/live/${DOMAIN}/fullchain.pem" ] && [ -f "${ROOT_DIR}/certs/live/${DOMAIN}/privkey.pem" ]; then
  echo "ℹ️  Найдены существующие Let's Encrypt сертификаты, копируем их..."
  cp -f "${ROOT_DIR}/certs/live/${DOMAIN}/fullchain.pem" "${ROOT_DIR}/certs/fullchain.pem"
  cp -f "${ROOT_DIR}/certs/live/${DOMAIN}/privkey.pem" "${ROOT_DIR}/certs/privkey.pem"
fi

if [ ! -f "${ROOT_DIR}/certs/fullchain.pem" ] || [ ! -f "${ROOT_DIR}/certs/privkey.pem" ]; then
  echo "🔐 Реальные сертификаты не найдены — создаём временные self-signed сертификаты (7 дней)..."
  set +e
  openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
    -keyout "${ROOT_DIR}/certs/privkey.pem" -out "${ROOT_DIR}/certs/fullchain.pem" \
    -subj "/CN=${DOMAIN}" \
    -addext "subjectAltName=DNS:${DOMAIN},DNS:${WWW_DOMAIN},IP:127.0.0.1" >/dev/null 2>&1
  RES=$?
  if [ ${RES} -ne 0 ]; then
    openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
      -keyout "${ROOT_DIR}/certs/privkey.pem" -out "${ROOT_DIR}/certs/fullchain.pem" \
      -subj "/CN=${DOMAIN}" >/dev/null 2>&1 || true
  fi
  set -e
  chmod 600 "${ROOT_DIR}/certs/privkey.pem" || true
  chmod 644 "${ROOT_DIR}/certs/fullchain.pem" || true
  echo "✅ Временные сертификаты созданы в ${ROOT_DIR}/certs (valid 7 days)."
else
  echo "ℹ️  ${ROOT_DIR}/certs уже содержит сертификаты — используем их."
fi

chmod 644 "${ROOT_DIR}/certs/fullchain.pem" "${ROOT_DIR}/certs/dhparam.pem" 2>/dev/null || true
chmod 600 "${ROOT_DIR}/certs/privkey.pem" 2>/dev/null || true
chown -R root:root "${ROOT_DIR}/certs" 2>/dev/null || true

echo "🛑 Останавливаем nginx контейнер если запущен..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" stop nginx 2>/dev/null || true

echo "🔧 Building app image and bringing up containers (без nginx)..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" build app
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d postgres redis app

echo "⏳ Ждем запуска app контейнера..."
sleep 10

echo "🔧 Запускаем nginx контейнер..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d nginx

sleep 3

echo "🔎 Проверяем логи nginx на ошибки загрузки сертификатов..."
NGINX_LOGS=$(${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" logs nginx 2>/dev/null || true)

if echo "${NGINX_LOGS}" | grep -Ei "cannot load certificate|BIO_new_file|No such file or directory" >/dev/null 2>&1; then
  echo "⚠️  nginx сообщает о проблемах с сертификатами — попробуем создать/перезаписать временные сертификаты и перезапустить nginx."
  mkdir -p "${ROOT_DIR}/certs"
  if [ ! -f "${ROOT_DIR}/certs/fullchain.pem" ] || [ ! -f "${ROOT_DIR}/certs/privkey.pem" ]; then
    openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
      -keyout "${ROOT_DIR}/certs/privkey.pem" -out "${ROOT_DIR}/certs/fullchain.pem" \
      -subj "/CN=${DOMAIN}" \
      -addext "subjectAltName=DNS:${DOMAIN},DNS:${WWW_DOMAIN},IP:127.0.0.1" >/dev/null 2>&1 || true
    chmod 600 "${ROOT_DIR}/certs/privkey.pem" || true
    chmod 644 "${ROOT_DIR}/certs/fullchain.pem" || true
    echo "✅ Temporary certs created to allow nginx to start."
  fi
  echo "🔁 Перезапускаем nginx контейнер..."
  ${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" restart nginx
  sleep 2
fi

echo "⏳ Ждем, пока nginx начнёт отдавать содержимое webroot (${WWW_DIR})..."
TEST_FILE="test-challenge-$(date +%s)-$RANDOM"
printf "ok" > "${WWW_DIR}/.well-known/acme-challenge/${TEST_FILE}"

CHECK_OK=false
for i in $(seq 1 ${MAX_CHECKS}); do
  echo -n "."
  if curl --silent --fail "http://localhost/.well-known/acme-challenge/${TEST_FILE}" >/dev/null 2>&1; then
    CHECK_OK=true
    break
  fi
  if curl --silent --fail "http://${DOMAIN}/.well-known/acme-challenge/${TEST_FILE}" >/dev/null 2>&1; then
    CHECK_OK=true
    break
  fi
  if curl --silent --fail "http://${WWW_DOMAIN}/.well-known/acme-challenge/${TEST_FILE}" >/dev/null 2>&1; then
    CHECK_OK=true
    break
  fi
  sleep ${SLEEP_BETWEEN}
done
echo

if [ "${CHECK_OK}" != "true" ]; then
  echo "❌ nginx не отдает тестовый файл: ${WWW_DIR}/.well-known/acme-challenge/${TEST_FILE}"
  echo "   Проверьте docker compose логи nginx: ${DOCKER_COMPOSE_CMD} --env-file ${ENV_FILE} -f ${COMPOSE_FILE} logs nginx"
  echo "   Убедитесь, что в конфиге nginx есть location /.well-known/acme-challenge/ root /var/www/certbot;"
  echo ""
  ${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" ps
  ${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" logs --tail=40 nginx
  exit 1
fi
echo "✅ nginx успешно отдает webroot. Продолжаем получение сертификата."

CERTBOT_ARGS=""
if [ "${STAGING}" = "true" ]; then
  CERTBOT_ARGS="--staging"
fi

echo "🔐 Запускаем certbot (docker) для ${DOMAIN} и ${WWW_DOMAIN}..."
docker run --rm \
  -v "${ROOT_DIR}/certs:/etc/letsencrypt" \
  -v "${WWW_DIR}:/var/www/certbot" \
  certbot/certbot certonly --webroot -w /var/www/certbot \
  -d "${DOMAIN}" -d "${WWW_DOMAIN}" \
  --email "${EMAIL}" --agree-tos --no-eff-email ${CERTBOT_ARGS}

CERT_RESULT=$?
if [ ${CERT_RESULT} -ne 0 ]; then
  echo "❌ certbot завершился с кодом ${CERT_RESULT}. Посмотрите вывод выше."
  exit 1
fi

if [ -f "${ROOT_DIR}/certs/live/${DOMAIN}/fullchain.pem" ] && [ -f "${ROOT_DIR}/certs/live/${DOMAIN}/privkey.pem" ]; then
  echo "🔐 Копируем новые сертификаты..."
  cp -f "${ROOT_DIR}/certs/live/${DOMAIN}/fullchain.pem" "${ROOT_DIR}/certs/fullchain.pem"
  cp -f "${ROOT_DIR}/certs/live/${DOMAIN}/privkey.pem" "${ROOT_DIR}/certs/privkey.pem"
  echo "✅ Сертификаты скопированы в ${ROOT_DIR}/certs (fullchain.pem / privkey.pem)."
else
  echo "⚠️  Ожидались сертификаты в ${ROOT_DIR}/certs/live/${DOMAIN}/ — но они не найдены. Проверьте вывод certbot."
fi

echo "🔐 Устанавливаем безопасные права на сертификаты..."
chmod 644 "${ROOT_DIR}/certs/fullchain.pem" "${ROOT_DIR}/certs/dhparam.pem" || true
chmod 600 "${ROOT_DIR}/certs/privkey.pem" || true

echo "🔁 Перезапускаем nginx контейнер..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" restart nginx

echo "✅ nginx перезапущен. HTTPS должен работать для ${DOMAIN} и ${WWW_DOMAIN}."

RENEW_SCRIPT="${ROOT_DIR}/scripts/certbot_renew.sh"
cat > "${RENEW_SCRIPT}" <<RENEW
#!/bin/bash
set -euo pipefail
ROOT_DIR="${ROOT_DIR}"
ENV_FILE="${ENV_FILE}"
COMPOSE_FILE="${COMPOSE_FILE}"
DOCKER_COMPOSE_CMD="${DOCKER_COMPOSE_CMD}"
DOMAIN="${DOMAIN}"
WWW_DIR="${WWW_DIR}"

cd "\${ROOT_DIR}"

# Renew certificates (certbot внутри docker)
docker run --rm -v "\${ROOT_DIR}/certs:/etc/letsencrypt" -v "\${WWW_DIR}:/var/www/certbot" certbot/certbot renew --webroot -w /var/www/certbot --quiet || exit 0

# Copy latest live certs (if present)
if [ -d "\${ROOT_DIR}/certs/live/\${DOMAIN}" ]; then
  cp -f "\${ROOT_DIR}/certs/live/\${DOMAIN}/fullchain.pem" "\${ROOT_DIR}/certs/fullchain.pem" || true
  cp -f "\${ROOT_DIR}/certs/live/\${DOMAIN}/privkey.pem" "\${ROOT_DIR}/certs/privkey.pem" || true
fi

# Restart nginx so it uses the renewed certs
\${DOCKER_COMPOSE_CMD} --env-file "\${ENV_FILE}" -f "\${COMPOSE_FILE}" restart nginx || true
RENEW

chmod +x "${RENEW_SCRIPT}"

CRON_ID_MARK="# certbot_renew_for_${DOMAIN}"
CRON_LINE="0 */12 * * * ${RENEW_SCRIPT} ${CRON_ID_MARK}"
if crontab -l 2>/dev/null | grep -F "${CRON_ID_MARK}" >/dev/null 2>&1; then
  echo "ℹ️  Cron для обновления сертификатов уже настроен."
else
  (crontab -l 2>/dev/null || true; echo "${CRON_LINE}") | crontab -
  echo "✅ Добавлена cron запись для автопродления сертификатов (каждые 12 часов)."
fi

echo "🎉 Готово! Проверьте сайт: https://${DOMAIN} и https://${WWW_DOMAIN}"
