FROM node:26.15.1-slim AS base
WORKDIR /app
COPY package.json package-lock.json ./

FROM base AS deps
RUN npm ci --omit=dev --no-fund --no-audit

# development and tests: docker-compose.yml mounts the code over this
FROM base AS dev
RUN npm ci --no-fund --no-audit
COPY . .
CMD ["npm", "run", "dev"]

FROM dev AS test
RUN npm test

FROM node:26.15.1-slim AS runtime
WORKDIR /app
ENV NODE_ENV=production
COPY --from=deps /app/node_modules ./node_modules
COPY . .
USER node
CMD ["node", "src/server.ts"]
