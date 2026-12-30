# Replacing secrets

This is how to replace each of the [installation's secrets](changes/0000/spec.md#secrets), either routinely or after one has leaked. No step loses data. Some cause a short outage, and one signs everyone out.

After a leak, replace the secret first and look for what was done with it afterward. If you do not know which secret leaked, or if someone could read Terraform's state, replace all of them in the order below.

## Before you start

You need the owner's Google, GitHub, and Cloudflare accounts, and a terminal in this repo that is signed in the way it is for `make up`. The installation must be online. If it is offline, run `make online` first.

Run `make up` with no changes of your own, so that nothing else is deployed along the way. Then run this once in each new terminal:

```sh
export PROJECT=$(sed -n 's/^google_project: *//p' installation.yaml | tr -d '"')
export KUBECONFIG="$PWD/_build/pumphouse-kubeconfig"
apply() { terraform -chdir="infra/$1" apply -var-file="$PWD/_build/$1.auto.json" "${@:2}"; }
```

`apply` shows what Terraform is about to do, and waits for `yes`. Each step below says what to expect. Answer anything else with `no`.

Two commands come up more than once:

- **Restart the app.** It reads its secrets only when it starts, and it is away for about a minute. Agent runs that are active go on.

  ```sh
  kubectl -n app rollout restart deployment/app && kubectl -n app rollout status deployment/app
  ```

- **Destroy a secret's old versions.** Secret Manager keeps them until you do. Do this only once the new version works.

  ```sh
  retire() {
    gcloud secrets versions list "$1" --project="$PROJECT" --filter='state!=DESTROYED' --sort-by='~createTime' --format='value(name.basename())' | tail -n +2 |
      while read -r version; do gcloud secrets versions destroy "$version" --secret="$1" --project="$PROJECT" --quiet; done
  }
  ```

If `.envrc` or another file of yours holds a copy of a secret, change it there too.

## Cloudflare API token

It can change the domain's DNS, the Worker, and the tunnel, so replace it first after a leak.

1. In Cloudflare, open **My Profile → API Tokens**, choose the token's menu, and press **Roll**. The old token stops working at once.
2. Put the new token in `CLOUDFLARE_API_TOKEN` where your terminal reads it, and load it again.
3. Run `make up`. It uses the token for every step in Cloudflare, so it shows that the new one works.

Nothing else holds this token.

## GitHub App private key

It can write to every project's repo. While the key is being replaced, which takes a few minutes, Pumphouse cannot reach GitHub.

1. On GitHub, open the organization's **Settings → Developer settings → GitHub Apps**, choose the App, and press **Generate a private key**. Your browser downloads a `.pem` file.
2. **After a leak only:** delete the old key on the same page now. GitHub refuses it from then on.
3. Disable the version that Cloud KMS signs with now, because `make up` imports a key only if none is enabled:

   ```sh
   OLD=$(gcloud kms keys versions list --key=github-app --keyring=pumphouse --location=us-central1 --project="$PROJECT" --filter=state=ENABLED --format='value(name.basename())')
   echo "$OLD"
   gcloud kms keys versions disable "$OLD" --key=github-app --keyring=pumphouse --location=us-central1 --project="$PROJECT"
   ```

   Use your own region if it is not `us-central1`.
4. Run `make up`, and give it the path of the `.pem` file when it asks. It imports the key and restarts the app with it.
5. Open a project and start a change, or continue one. If its branch is pushed, the new key works. If anything went wrong, run the command from step 3 with `enable` in place of `disable`, and `make up` again.
6. Delete the old key on GitHub, unless you already did. Then destroy the old version and the file:

   ```sh
   gcloud kms keys versions destroy "$OLD" --key=github-app --keyring=pumphouse --location=us-central1 --project="$PROJECT"
   rm -i ~/Downloads/*.private-key.pem
   ```

## Gemini API key

Each runner reads it when its run starts, so nothing has to restart.

1. In Google AI Studio, open **API keys**, and create a new key in the same project as the old one.
2. Store it. The command waits for you to paste the key, and does not show it:

   ```sh
   (read -rs value && printf %s "$value" | gcloud secrets versions add gemini-api-key --data-file=- --project="$PROJECT")
   ```

3. Start a run to see that it works.
4. Delete the old key in Google AI Studio. Runs that started with it end with an error, and can be continued. After a leak, do this right after step 2 and do not wait for them.
5. Run `retire gemini-api-key`.

## GitHub OAuth app client secret

GitHub accepts two client secrets at once, so nobody notices this.

1. On GitHub, open the organization's **Settings → Developer settings → OAuth Apps**, choose the app, and press **Generate a new client secret**.
2. Store it, and restart the app:

   ```sh
   (read -rs value && printf %s "$value" | gcloud secrets versions add github-oauth-client-secret --data-file=- --project="$PROJECT")
   ```

3. Sign out and sign in again, to see that it works.
4. Delete the old client secret on GitHub, and run `retire github-oauth-client-secret`. After a leak, delete it right after step 2.

## GitHub App webhook secret

1. Make a new one, store it, and copy it to the clipboard:

   ```sh
   (value=$(openssl rand -hex 32) && printf %s "$value" | gcloud secrets versions add github-webhook-secret --data-file=- --project="$PROJECT" && printf %s "$value" | pbcopy)
   ```

   On Linux, use `wl-copy` or `xclip -selection clipboard` in place of `pbcopy`.
2. On GitHub, open the App's settings, paste it into **Webhook secret**, and save.
3. Restart the app. It refuses GitHub's webhooks between steps 2 and 3, and catches up on what it missed when it starts.
4. In the App's settings, open **Advanced → Recent Deliveries**. After the next push, the newest delivery has a green check mark.
5. Run `retire github-webhook-secret`, and clear the clipboard.

## Session signing key

Everyone is signed out, and signs in again.

1. Terraform replaces the key and its version in Secret Manager: 2 to add, 2 to destroy.

   ```sh
   apply data -replace=random_password.session_signing_key
   ```

2. Restart the app.

## Worker's secret

The app refuses every request from the end of the first command until it has restarted, which takes two or three minutes. Pages that are open connect again by themselves.

1. Terraform gives the Worker a new secret, and then stores the same one for the app. Expect 1 to add, 1 to change, 1 to destroy, and then 1 to add, 1 to destroy.

   ```sh
   apply edge -replace=random_password.worker_secret && apply data
   ```

2. Restart the app.

## Turnstile secret key

The CAPTCHA is replaced along with its key, so viewers cannot start a session until step 2 ends. That takes several minutes. People who are already signed in, or who sign in with GitHub, notice only the app's restart.

1. Expect 1 to add, 1 to destroy.

   ```sh
   apply edge -replace=cloudflare_turnstile_widget.captcha
   ```

2. Run `make up`. It stores the new secret, and restarts the app with the new CAPTCHA.
3. Open the app in a private window, and start a session as a viewer.

## Tunnel token

Every site is away from step 3 until the tunnel is back, usually less than a minute.

1. Give the tunnel a new secret. The command shows only whether it worked.

   ```sh
   API="https://api.cloudflare.com/client/v4/accounts/$(sed -n 's/^ *account_id: *//p' installation.yaml | tr -d '"')/cfd_tunnel"
   cloudflare() { curl --silent --show-error --config <(printf 'header = "Authorization: Bearer %s"\n' "$CLOUDFLARE_API_TOKEN") "$@"; }
   TUNNEL=$(cloudflare "$API?name=pumphouse&is_deleted=false" | jq -r '.result[0].id')
   openssl rand -base64 32 | jq -R '{name: "pumphouse", tunnel_secret: .}' | cloudflare -X PATCH -H 'Content-Type: application/json' --data @- "$API/$TUNNEL" | jq '{success, errors}'
   ```

2. Terraform reads the new token and stores it. The first command changes no resources. Expect 1 to add, 1 to destroy from the second.

   ```sh
   apply edge && apply data
   ```

3. Start the tunnel with it:

   ```sh
   kubectl -n edge rollout restart deployment/cloudflared && kubectl -n edge rollout status deployment/cloudflared
   ```

4. **After a leak only:** a program that already connected with the old token stays connected until you disconnect all of them. The cluster's own tunnel connects again by itself.

   ```sh
   cloudflare -X DELETE "$API/$TUNNEL/connections" | jq '{success, errors}'
   ```

## Afterward

1. Open `https://app.<domain>`, a project's production site, and a page that needs GitHub, such as a change with an open pull request.
2. Run `make up` once more. It should change nothing.
3. Terraform's state keeps its earlier versions in the `<Google Cloud project>-pumphouse-state` bucket. They hold only values that no longer work, once every secret in them is replaced.
