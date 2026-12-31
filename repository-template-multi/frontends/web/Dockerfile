FROM node:26.15.1-slim AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-fund --no-audit

# development: docker-compose.yml mounts src/ over this
FROM deps AS dev
COPY . .
CMD ["npm", "run", "dev", "--", "--host", "0.0.0.0"]

FROM dev AS test
RUN npm test

FROM dev AS build
RUN npm run build

FROM nginxinc/nginx-unprivileged:1.30.6-alpine AS runtime
# none = closed, until server-manager says otherwise
ENV FRONTEND_ACCESS=none NGINX_ENVSUBST_FILTER=^FRONTEND_ACCESS$
COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY --from=build /app/dist /usr/share/nginx/html
