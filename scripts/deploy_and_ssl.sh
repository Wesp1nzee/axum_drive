#!/bin/bash
set -euo pipefail

# scripts/deploy_and_ssl.sh
# Usage: ./scripts/deploy_and_ssl.sh [prod]
# Default environment: prod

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

echo "ℹ️  Domain: ${DOMAIN}"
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

# Создаем необходимые директории
WWW_DIR="./www/certbot"
mkdir -p "${WWW_DIR}"
mkdir -p ./certs
mkdir -p ./static

# Создаем dhparam если не существует
if [ ! -f "./certs/dhparam.pem" ]; then
  echo "🔐 Генерируем dhparam (2048 бит) — может занять время..."
  openssl dhparam -out ./certs/dhparam.pem 2048
  echo "✅ dhparam.pem создан."
fi

# Проверяем существующие реальные сертификаты
if [ -f "./certs/live/${DOMAIN}/fullchain.pem" ] && [ -f "./certs/live/${DOMAIN}/privkey.pem" ]; then
  echo "ℹ️  Найдены существующие Let's Encrypt сертификаты, копируем их..."
  cp "./certs/live/${DOMAIN}/fullchain.pem" "./certs/fullchain.pem"
  cp "./certs/live/${DOMAIN}/privkey.pem" "./certs/privkey.pem"
elif [ ! -f "./certs/fullchain.pem" ] || [ ! -f "./certs/privkey.pem" ]; then
  echo "🔐 Real certificates not found — создаём временные self-signed сертификаты..."
  set +e
  openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
    -keyout ./certs/privkey.pem -out ./certs/fullchain.pem \
    -subj "/CN=${DOMAIN}" -addext "subjectAltName=DNS:${DOMAIN},IP:127.0.0.1" >/dev/null 2>&1
  RES=$?
  if [ ${RES} -ne 0 ]; then
    # fallback (без addext)
    openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
      -keyout ./certs/privkey.pem -out ./certs/fullchain.pem \
      -subj "/CN=${DOMAIN}" >/dev/null 2>&1 || true
  fi
  set -e
  echo "✅ Временные сертификаты созданы (valid 7 days)."
else
  echo "ℹ️  ./certs уже содержит сертификаты — используем их."
fi

# Устанавливаем права на сертификаты
chmod 644 ./certs/fullchain.pem ./certs/dhparam.pem 2>/dev/null || true
chmod 600 ./certs/privkey.pem 2>/dev/null || true
chown -R root:root ./certs 2>/dev/null || true

# Останавливаем nginx если он запущен (чтобы избежать конфликтов с портами)
echo "🛑 Останавливаем nginx контейнер если запущен..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" stop nginx 2>/dev/null || true

echo "🔧 Building app image and bringing up containers (без nginx)..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" build app
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d postgres redis app

# Ждем пока app запустится
echo "⏳ Ждем запуска app контейнера..."
sleep 10

# Теперь запускаем nginx
echo "🔧 Запускаем nginx контейнер..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d nginx

sleep 5

sleep 1

echo "🔎 Проверяем логи nginx на ошибки загрузки сертификатов..."
NGINX_LOGS=$(${DOCKER_COMPOSE_CMD} -f "${COMPOSE_FILE}" logs nginx 2>/dev/null || true)

if echo "${NGINX_LOGS}" | grep -Ei "cannot load certificate|BIO_new_file|No such file or directory|cannot load certificate" >/dev/null 2>&1; then
  echo "⚠️ Обнаружена ошибка: nginx не может загрузить сертификат. Попробуем создать временные self-signed сертификаты в ./certs и перезапустить nginx."
  mkdir -p ./certs

  if [ ! -f "./certs/fullchain.pem" ] || [ ! -f "./certs/privkey.pem" ]; then
    echo "🔐 Генерируем временные self-signed сертификаты для ${DOMAIN} (7 дней)..."

    openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
      -keyout ./certs/privkey.pem -out ./certs/fullchain.pem \
      -subj "/CN=${DOMAIN}" -addext "subjectAltName=DNS:${DOMAIN},IP:127.0.0.1" >/dev/null 2>&1 || \
    openssl req -x509 -nodes -days 7 -newkey rsa:2048 \
      -keyout ./certs/privkey.pem -out ./certs/fullchain.pem \
      -subj "/CN=${DOMAIN}" >/dev/null 2>&1 || true

    chmod 600 ./certs/privkey.pem || true
    chmod 644 ./certs/fullchain.pem || true
    echo "✅ Временные сертификаты созданы в ./certs"
  else
    echo "ℹ️ ./certs уже содержит сертификаты — используем их."
  fi

  echo "🔁 Перезапускаем nginx контейнер..."
  ${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" restart nginx

  sleep 2
fi

echo "⏳ Ждем, пока nginx начнёт отдавать содержимое webroot (${WWW_DIR})..."

TEST_FILE="test-challenge-$(date +%s)-$RANDOM"
mkdir -p "${WWW_DIR}/.well-known/acme-challenge"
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
  sleep ${SLEEP_BETWEEN}
done
echo

if [ "${CHECK_OK}" != "true" ]; then
  echo "❌ nginx не отдает тестовый файл в ${WWW_DIR}/.well-known/acme-challenge/${TEST_FILE}"
  echo "   Проверьте docker compose логи nginx: ${DOCKER_COMPOSE_CMD} -f ${COMPOSE_FILE} logs nginx"
  echo "   Убедитесь, что в конфиге nginx есть location /.well-known/acme-challenge/ root /var/www/certbot;"
  echo ""
  echo "🔍 Проверим статус контейнеров:"
  ${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" ps
  echo ""
  echo "🔍 Последние логи nginx:"
  ${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" logs --tail=20 nginx
  exit 1
fi
echo "✅ nginx успешно отдает webroot. Продолжаем получение сертификата."

# Получаем реальные сертификаты Let's Encrypt
CERTBOT_ARGS=""
if [ "${STAGING}" = "true" ]; then
  CERTBOT_ARGS="--staging"
fi

echo "🔐 Запускаем certbot (docker) для domain ${DOMAIN}..."
docker run --rm -it \
  -v "$(pwd)/certs:/etc/letsencrypt" \
  -v "$(pwd)/${WWW_DIR}:/var/www/certbot" \
  certbot/certbot certonly --webroot -w /var/www/certbot -d "${DOMAIN}" --email "${EMAIL}" --agree-tos --no-eff-email ${CERTBOT_ARGS}

CERT_RESULT=$?
if [ ${CERT_RESULT} -ne 0 ]; then
  echo "❌ certbot завершился с кодом ${CERT_RESULT}. Посмотрите вывод выше."
  exit 1
fi

# Копируем новые сертификаты в правильное место
if [ -f "./certs/live/${DOMAIN}/fullchain.pem" ] && [ -f "./certs/live/${DOMAIN}/privkey.pem" ]; then
  echo "🔐 Копируем новые сертификаты..."
  cp "./certs/live/${DOMAIN}/fullchain.pem" "./certs/fullchain.pem"
  cp "./certs/live/${DOMAIN}/privkey.pem" "./certs/privkey.pem"
  echo "✅ Сертификаты скопированы."
fi

echo "✅ Сертификаты получены и лежат в ./certs (fullchain.pem / privkey.pem)."

echo "🔐 Устанавливаем безопасные права на сертификаты..."
chmod 644 ./certs/fullchain.pem ./certs/dhparam.pem || true
chmod 600 ./certs/privkey.pem || true

if [ ! -f "./certs/dhparam.pem" ]; then
  echo "🔐 Генерируем dhparam (2048 бит) — может занять время. Если хотите пропустить, удалите этот шаг."
  openssl dhparam -out ./certs/dhparam.pem 2048
fi

echo "🔁 Перезапускаем nginx контейнер..."
${DOCKER_COMPOSE_CMD} --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" restart nginx

echo "✅ nginx перезапущен. HTTPS должен работать."

# Настройка cron для автообновления
CRON_CMD="docker run --rm -v $(pwd)/certs:/etc/letsencrypt -v $(pwd)/${WWW_DIR}:/var/www/certbot certbot/certbot renew --quiet && cp $(pwd)/certs/live/${DOMAIN}/fullchain.pem $(pwd)/certs/fullchain.pem && cp $(pwd)/certs/live/${DOMAIN}/>CRONLINE="0 */12 * * * ${CRON_CMD}"

if crontab -l 2>/dev/null | grep -F "certbot renew" >/dev/null 2>&1; then
  echo "ℹ️  Cron для обновления сертификатов уже настроен."
else
  (crontab -l 2>/dev/null || true; echo "${CRONLINE}") | crontab -
  echo "✅ Добавлена cron запись для автопродления сертификатов (каждые 12 часов)."
fi
echo "🎉 Готово! Проверьте сайт: https://${DOMAIN}"