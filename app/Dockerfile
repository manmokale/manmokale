# Serves the Flutter web builds. CI runs `flutter build web` first for the
# app and the admin app (see .github/workflows/deploy.yml); this image only
# packages them: build/web at preetoo.com, build/admin at admin.preetoo.com.
FROM nginx:1.27-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY build/web /usr/share/nginx/html
COPY build/admin /usr/share/nginx/admin
