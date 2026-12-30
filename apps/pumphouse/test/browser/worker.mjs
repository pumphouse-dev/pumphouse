import http from "node:http";
import net from "node:net";

// This stands in for the Worker, which adds the secret to requests and to LiveView connections.
export async function startWorker({ port, app, secret, beforeConnection = async () => {} }) {
  const worker = http.createServer((request, response) => {
    const headers = { ...request.headers, "x-pumphouse-worker": secret };
    const onward = http.request({ host: "127.0.0.1", port: app, path: request.url, method: request.method, headers }, (answer) => {
      response.writeHead(answer.statusCode, answer.rawHeaders);
      answer.pipe(response);
    });
    request.pipe(onward);
  });
  worker.on("upgrade", async (request, socket) => {
    socket.on("error", () => socket.destroy());
    await beforeConnection();
    const onward = net.connect(app, "127.0.0.1", () => {
      const lines = [`${request.method} ${request.url} HTTP/1.1`, `x-pumphouse-worker: ${secret}`];
      for (let i = 0; i < request.rawHeaders.length; i += 2) lines.push(`${request.rawHeaders[i]}: ${request.rawHeaders[i + 1]}`);
      onward.write(lines.join("\r\n") + "\r\n\r\n");
      socket.pipe(onward).pipe(socket);
    });
    onward.on("error", () => socket.destroy());
    socket.on("error", () => onward.destroy());
  });
  await new Promise((ready) => worker.listen(port, "127.0.0.1", ready));
}
