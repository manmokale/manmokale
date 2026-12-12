# Serves the Flutter web build. CI runs `flutter build web` first (see
# .github/workflows/deploy.yml); this image only packages build/web.
FROM nginx:1.27-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY build/web /usr/share/nginx/html
