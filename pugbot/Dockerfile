# Keep the Node version in step with .nvmrc
FROM node:24-slim AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts
COPY . .
# Compiles to dist/ and plays test pugs through it. The bot expects data/ to exist.
RUN mkdir -p data/channels data/games && npm test
RUN npm prune --omit=dev --ignore-scripts

FROM node:24-slim
ENV NODE_ENV=production
WORKDIR /app
COPY --from=build /app/package.json ./
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY data/maps.json ./data/maps.json
# New volumes copy this ownership, so the bot can write to them without being root.
RUN mkdir -p data/channels data/games && chown node:node data/channels data/games
USER node
CMD ["node", "--enable-source-maps", "dist/index.js"]
