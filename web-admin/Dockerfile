FROM node:22-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
# BuildKit cache mount keeps the npm download cache warm across image rebuilds.
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund
COPY . .
RUN npm run build

FROM nginx:1.27-alpine
# The TLS overlay's healthcheck verifies the handshake instead of waving it through with
# `wget --no-check-certificate`, which needs the openssl CLI (busybox wget cannot take a CA file).
# Measured cost: openssl-3.3.7-r2 installed size 769 KiB on top of this 75.9MB image; libssl/libcrypto
# were already present for nginx itself.
RUN apk add --no-cache openssl
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
EXPOSE 80
HEALTHCHECK --interval=30s --timeout=3s --retries=3 CMD wget -qO- http://127.0.0.1/healthz >/dev/null || exit 1
