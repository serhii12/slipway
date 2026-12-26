FROM node:24-alpine@sha256:deb5d6677935319519001805859a80efb24b45a7e9e291f574809f3b938eba6f
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY . .
ARG GIT_SHA
ENV GIT_SHA=$GIT_SHA
USER node
CMD ["sh", "-c", "node migrate.js && exec node server.js"]
