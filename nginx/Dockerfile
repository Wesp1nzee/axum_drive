FROM nginx:alpine

RUN apk add --no-cache curl bash gettext

COPY nginx.prod.entrypoint.sh /usr/local/bin/nginx.prod.entrypoint.sh
RUN chmod +x /usr/local/bin/nginx.prod.entrypoint.sh

CMD ["/bin/sh", "-c", "/usr/local/bin/nginx.prod.entrypoint.sh"]