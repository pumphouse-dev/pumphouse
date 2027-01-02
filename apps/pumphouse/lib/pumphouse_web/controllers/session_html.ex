defmodule PumphouseWeb.SessionHTML do
  use PumphouseWeb, :component

  attr :actor, :any, required: true
  attr :error, :string, required: true
  attr :site_key, :string, required: true

  def new(assigns) do
    ~H"""
    <main class="sign-in">
      <h1><.mark />Pumphouse</h1>
      <p class="muted">Agentic development that flows</p>
      <p :if={@error} class="error" role="alert"><.icon name="fail" /> {@error}</p>
      <p :if={@actor}><a class="button" href="/projects">Continue to projects</a></p>
      <section class="panel">
        <h2>Look around</h2>
        <p class="muted">Anyone can view projects after a short check.</p>
        <form action="/api/session" method="post">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <div class="cf-turnstile" data-sitekey={@site_key} data-theme="dark"></div>
          <button class="button" type="submit">View projects</button>
        </form>
      </section>
      <section class="panel">
        <h2>Take part</h2>
        <p class="muted">
          Invited users may sign in with GitHub. Pumphouse reads only your public profile.
        </p>
        <form action="/session/github" method="post">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <button class="button primary" type="submit">Sign in with GitHub</button>
        </form>
      </section>
      <p>
        <a href="https://www.pumphouse.dev" rel="noopener noreferrer" target="_blank">Learn more about Pumphouse</a>
      </p>
    </main>
    <script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer>
    </script>
    """
  end
end
