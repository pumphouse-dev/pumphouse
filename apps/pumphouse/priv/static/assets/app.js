const token = document.querySelector("meta[name='csrf-token']").content;
const live = new LiveView.LiveSocket("/live", Phoenix.Socket, { params: { _csrf_token: token } });
live.connect();

window.addEventListener("phx:reset", ({ detail }) => document.getElementById(detail.id)?.reset());
