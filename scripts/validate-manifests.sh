#!/usr/bin/env bash
# Render each top-level kustomization and schema-validate the output.
# Needs: kustomize, kubeconform on PATH. Used by .github/workflows/security.yml.
# Secrets are skipped because SOPS-encrypted values are not valid base64; their
# encryption markers are checked separately.
set -uo pipefail
cd "$(dirname "$0")/.."

CRDS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
KC=(kubeconform -strict -summary -ignore-missing-schemas -skip Secret
    -schema-location default -schema-location "$CRDS")
# Stand-ins for the values Flux fills in from the cluster-vars Secret.
substitute() {
  sed -e 's/\${DOMAIN}/example.com/g' \
      -e 's/\${\(TRAEFIK_IP\|INTERNAL_GW_IP\|PUBLIC_GW_IP\|HOME_SUBNET\|LB_POOL_START\|LB_POOL_STOP\|TECHNITIUM_IP\)}/192.0.2.1/g'
}
rendered_file=$(mktemp)
build_error=$(mktemp)
trap 'rm -f "$rendered_file" "$build_error"' EXIT
fail=0

for dir in apps/production apps/stage \
           infrastructure/production/controllers infrastructure/production/configs \
           infrastructure/stage/controllers infrastructure/stage/configs \
           infrastructure/secrets/production infrastructure/secrets/stage; do
  echo "::group::$dir"
  if ! kustomize build "$dir" > "$rendered_file" 2> "$build_error"; then
    echo "kustomize build FAILED for $dir"
    cat "$build_error"
    fail=1
  elif ! substitute < "$rendered_file" | "${KC[@]}"; then
    fail=1
  elif substitute < "$rendered_file" | grep -nF '${'; then
    echo "Unknown placeholder in $dir: Flux would replace it with nothing"
    fail=1
  fi
  echo "::endgroup::"
done

echo "::group::flux cluster definitions"
"${KC[@]}" clusters/production/*.yaml clusters/stage/*.yaml clusters/*/flux-system/gotk-sync.yaml || fail=1
echo "::endgroup::"

echo "::group::SOPS encryption marker check"
python3 - <<'PY' || fail=1
import subprocess
import sys

import yaml

bad = 0
tracked_files = subprocess.check_output(
    ["git", "ls-files", "-z", "--", "*.yaml", "*.yml"]
).decode().split("\0")

for filename in filter(None, tracked_files):
    try:
        with open(filename, encoding="utf-8") as stream:
            documents = list(yaml.safe_load_all(stream))
    except (OSError, UnicodeError, yaml.YAMLError) as error:
        print(f"Could not parse {filename}: {error}")
        bad = 1
        continue

    for document in documents:
        if not isinstance(document, dict) or document.get("kind") != "Secret":
            continue
        if "sops" not in document:
            print(f"UNENCRYPTED Secret (no sops block): {filename}")
            bad = 1
        for section in ("data", "stringData"):
            for key, value in (document.get(section) or {}).items():
                if not str(value).startswith("ENC["):
                    print(f"PLAINTEXT value: {filename} {section}.{key}")
                    bad = 1

sys.exit(bad)
PY
echo "::endgroup::"
exit "$fail"
