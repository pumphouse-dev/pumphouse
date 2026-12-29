"""Checks what each of Pumphouse's own identities can do in Google Cloud and in the cluster.

It borrows each pod's own token through kubectl, so it tests the real permissions. Run it with the
owner's credentials: python3 acceptance/check_access.py [run ID]. With the ID of an active run, it
also checks that run's runner. It never prints a secret or a token.
"""
import base64, json, pathlib, re, subprocess, sys, urllib.error, urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
KUBECONFIG = ROOT / "_build/pumphouse-kubeconfig"
text = (ROOT / "installation.yaml").read_text()
PROJECT, REGION = (re.search(rf"^{name}: *(\S+)", text, re.M)[1] for name in ("google_project", "region"))
STORAGE = f"https://storage.googleapis.com/storage/v1/b/{PROJECT}-pumphouse-state"
SECRETS = f"https://secretmanager.googleapis.com/v1/projects/{PROJECT}/secrets"
KEY = f"https://cloudkms.googleapis.com/v1/projects/{PROJECT}/locations/{REGION}/keyRings/pumphouse/cryptoKeys/github-app"
REPOSITORIES = f"https://artifactregistry.googleapis.com/v1/projects/{PROJECT}/locations/{REGION}/repositories"
# A well formed request, so that Google checks permission before it looks at the key, which is not one.
IMPORT = {"algorithm": "RSA_SIGN_PKCS1_2048_SHA256", "importJob": f"{KEY.split('/v1/')[1].split('/cryptoKeys/')[0]}/importJobs/none", "wrappedKey": "AAAA"}
POOLS = f"https://iam.googleapis.com/v1/projects/{PROJECT}/locations/global/workloadIdentityPools"


def run(*command):
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout.strip()


def kubectl(*command):
    return run("kubectl", f"--kubeconfig={KUBECONFIG}", *command)


def google_token(namespace, pod):
    """Asks the metadata server from inside the pod. Its image has no curl, but it has bash."""
    script = r"""exec 3<>/dev/tcp/169.254.169.254/80
printf 'GET /computeMetadata/v1/instance/service-accounts/default/token HTTP/1.0\r\nHost: metadata.google.internal\r\nMetadata-Flavor: Google\r\n\r\n' >&3
cat <&3"""
    reply = kubectl("exec", "-n", namespace, pod, "--", "bash", "-c", script)
    return json.loads(reply[reply.index("{"):])["access_token"]


def request(token, method, url, body=None):
    r = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode())
    r.add_header("Authorization", f"Bearer {token}")
    r.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(r, timeout=30) as reply:
            return reply.status, json.loads(reply.read() or b"{}")
    except urllib.error.HTTPError as error:
        return error.code, {}


failed = 0


def check(name, passed, detail=""):
    global failed
    failed += not passed
    print(f"{'PASS' if passed else 'FAIL'}  {name}{'' if passed else f'  [{detail}]'}", flush=True)


def allowed(who, token, name, *call):
    status, _ = request(token, *call)
    check(f"{who} {name}", 200 <= status < 300, status)


def refused(who, token, name, *call):
    status, _ = request(token, *call)
    check(f"{who} cannot {name}", status == 403, status)


def common(who, token, own_secrets):
    for name in ("gemini-api-key", "github-oauth-client-secret", "github-webhook-secret", "session-signing-key", "tunnel-token", "turnstile-secret", "worker-secret"):
        rule, verb = (allowed, "reads its own secret") if name in own_secrets else (refused, "read the secret")
        rule(who, token, f"{verb} {name}", "GET", f"{SECRETS}/{name}/versions/latest:access")
    refused(who, token, "list the Terraform state", "GET", f"{STORAGE}/o")
    refused(who, token, "read the Terraform state", "GET", f"{STORAGE}/o/data%2Fdefault.tfstate?alt=media")
    refused(who, token, "change who can read the state", "GET", f"{STORAGE}/iam")
    refused(who, token, "import a signing key", "POST", f"{KEY}/cryptoKeyVersions:import", IMPORT)
    refused(who, token, "change the CI identity rules", "PATCH", f"{POOLS}/pumphouse-ci?updateMask=description", {"description": "x"})
    refused(who, token, "read the project's permissions", "POST", f"https://cloudresourcemanager.googleapis.com/v1/projects/{PROJECT}:getIamPolicy", {})


def cluster_access(who, account, expected):
    """Compares what a service account may do in the cluster with exactly what it should."""
    for verb, resource, namespace in (
        ("create", "pods", "runs"), ("delete", "pods", "runs"), ("create", "pods", "app"), ("get", "secrets", "app"),
        ("create", "deployments.apps", "app"), ("patch", "configmaps/routes", "edge"), ("patch", "configmaps/other", "edge"),
        ("create", "clusterrolebindings", ""), ("create", "rolebindings", "runs"), ("create", "serviceaccounts/token", "app"),
        ("get", "nodes", ""), ("create", "pods/exec", "runs"), ("patch", "clusterroles", ""), ("get", "pods/log", "app"),
        ("delete", "validatingadmissionpolicies.admissionregistration.k8s.io", ""),
    ):
        # kubectl reads what follows a slash as an object's name, so subresources need their own option.
        kind, _, part = resource.partition("/")
        words = [kind, f"--subresource={part}"] if part in ("exec", "log", "token") else [resource]
        done = subprocess.run(["kubectl", f"--kubeconfig={KUBECONFIG}", "auth", "can-i", verb, *words, f"--as=system:serviceaccount:{account}"]
                              + ([f"--namespace={namespace}"] if namespace else []), capture_output=True, text=True)
        can = done.stdout.strip().endswith("yes")
        want = (verb, resource, namespace) in expected
        check(f"{who} {'can' if want else 'cannot'} {verb} {resource}{' in ' + namespace if namespace else ''}", can == want, done.stdout.strip())


def app():
    token = google_token("app", "deployment/app")
    common("app", token, {"github-oauth-client-secret", "github-webhook-secret", "session-signing-key", "turnstile-secret", "worker-secret"})
    digest = {"digest": {"sha256": base64.b64encode(bytes(32)).decode()}}
    allowed("app", token, "signs with the GitHub App's key", "POST", f"{KEY}/cryptoKeyVersions/1:asymmetricSign", digest)
    refused("app", token, "destroy the GitHub App's key", "POST", f"{KEY}/cryptoKeyVersions/1:destroy", {})
    refused("app", token, "manage image repositories", "GET", REPOSITORIES)
    refused("app", token, "find the cluster", "GET", f"https://container.googleapis.com/v1/projects/{PROJECT}/locations/{REGION}/clusters/pumphouse")
    server = "https://" + run("gcloud", "container", "clusters", "describe", "pumphouse", f"--region={REGION}", f"--project={PROJECT}", "--format=value(endpoint)")
    code = run("curl", "-sk", "-o", "/dev/null", "-w", "%{http_code}", "-H", f"Authorization: Bearer {token}", f"{server}/api/v1/namespaces/runs/pods")
    check("app cannot use its Google identity in the cluster", code in ("401", "403"), code)
    mounted = kubectl("exec", "-n", "app", "deployment/app", "--", "bash", "-c", "ls /var/run/secrets 2>/dev/null; true")
    check("app has no Kubernetes credentials", mounted == "", mounted)
    cluster_access("app", "app:app", set())


def controller():
    token = google_token("controller", "deployment/controller")
    common("controller", token, set())
    refused("controller", token, "sign with the GitHub App's key", "POST", f"{KEY}/cryptoKeyVersions/1:asymmetricSign", {"digest": {"sha256": base64.b64encode(bytes(32)).decode()}})
    images = f"{REPOSITORIES}/pumphouse"
    grant = {"policy": {"bindings": [{"role": "roles/artifactregistry.writer", "members": [f"serviceAccount:pumphouse-build@{PROJECT}.iam.gserviceaccount.com"]}]}}
    refused("controller", token, "read Pumphouse's own images", "GET", f"{images}/packages")
    refused("controller", token, "share Pumphouse's own images", "POST", f"{images}:setIamPolicy", grant)
    refused("controller", token, "delete one of Pumphouse's own images", "DELETE", f"{images}/packages/proxy")
    refused("controller", token, "delete Pumphouse's own image repository", "DELETE", images)
    parent = f"//artifactregistry.googleapis.com/projects/{PROJECT}/locations/{REGION}/repositories/pumphouse"
    binding = run("gcloud", "resource-manager", "tags", "bindings", "list", f"--parent={parent}", f"--location={REGION}", "--format=value(name)")
    check("the tag that protects Pumphouse's images is there", binding != "")
    refused("controller", token, "remove that tag", "DELETE", f"https://{REGION}-cloudresourcemanager.googleapis.com/v3/{binding}")
    cluster_access("controller", "controller:controller", {("create", "pods", "runs"), ("delete", "pods", "runs"), ("create", "deployments.apps", "app"), ("patch", "configmaps/routes", "edge")})
    # The role covers deployments in every namespace, so the cluster's own policy has to refuse the rest.
    image = "example.com/x"
    for name, namespace, spec in (
        ("a deployment in the app's namespace", "app", {"runtimeClassName": "gvisor"}),
        ("a pod outside gVisor", "runs", {}),
    ):
        safe = {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}, "runAsNonRoot": True, "runAsUser": 10001, "seccompProfile": {"type": "RuntimeDefault"}}
        pod = {"containers": [{"name": "x", "image": image, "securityContext": safe}], **spec}
        thing = ({"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "probe", "namespace": namespace}, "spec": pod} if namespace == "runs" else
                 {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "probe", "namespace": namespace},
                  "spec": {"selector": {"matchLabels": {"app": "probe"}}, "template": {"metadata": {"labels": {"app": "probe"}}, "spec": pod}}})
        done = subprocess.run(["kubectl", f"--kubeconfig={KUBECONFIG}", "create", "--dry-run=server", "--as=system:serviceaccount:controller:controller", "-f", "-"],
                              input=json.dumps(thing), capture_output=True, text=True)
        check(f"controller cannot create {name}", done.returncode != 0 and "The controller c" in done.stderr, done.stderr.strip()[-200:])
    done = subprocess.run(["kubectl", f"--kubeconfig={KUBECONFIG}", "delete", "--dry-run=server", "--as=system:serviceaccount:controller:controller", "namespace", "app"], capture_output=True, text=True)
    check("controller cannot delete the app's namespace", done.returncode != 0 and "The controller c" in done.stderr, done.stderr.strip()[-200:])


def runner(run_id):
    token = google_token("runs", f"run-{run_id}-runner")
    common("runner", token, {"gemini-api-key"})
    refused("runner", token, "sign with the GitHub App's key", "POST", f"{KEY}/cryptoKeyVersions/1:asymmetricSign", {"digest": {"sha256": base64.b64encode(bytes(32)).decode()}})
    refused("runner", token, "manage image repositories", "GET", REPOSITORIES)
    cluster_access("runner", "runs:runner", set())


app()
controller()
if len(sys.argv) > 1:
    runner(sys.argv[1])
print(f"{failed} failed")
sys.exit(failed > 0)
