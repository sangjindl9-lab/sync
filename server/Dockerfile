# 빌드 컨텍스트는 저장소 루트(contract/ 를 함께 담기 위해)
FROM node:22-alpine AS build
WORKDIR /app/server
COPY server/package.json server/package-lock.json ./
RUN npm ci
COPY server/tsconfig.json ./
COPY server/src ./src
RUN npm run build && npm prune --omit=dev

FROM node:22-alpine
ENV NODE_ENV=production
WORKDIR /app/server
COPY --from=build /app/server/node_modules ./node_modules
COPY --from=build /app/server/dist ./dist
COPY server/package.json ./
COPY server/migrations ./migrations
COPY contract /app/contract
USER node
EXPOSE 8080
CMD ["node", "dist/main.js"]
