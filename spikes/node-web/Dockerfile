FROM node:26.15.1-trixie-slim
COPY server.js /app/server.js
WORKDIR /app
USER 10001
ENV HOME=/tmp
CMD ["node", "server.js"]
