#!/usr/bin/env bash
#
# Prepares gh and (optionally) nctl to work on a single project: removes all
# existing credentials and logs in again with project scoped ones.
#
# Works without a keyring: the new secrets are stored in plain text files.

set -euo pipefail

# Tokens from the environment take precedence over stored logins.
for var in GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN; do
    if [[ -n "${!var:-}" ]]; then
        echo "Warning: $var is set in your shell and will override the gh login. Unset it." >&2
        unset "$var"
    fi
done
unset NCTL_API_CLIENT_ID NCTL_API_CLIENT_SECRET NCTL_ORGANIZATION

# ask <variable> <prompt>
ask() {
    read -rp "$2: " "$1"
    [[ -n "${!1}" ]] || { echo "$2 must not be empty" >&2; exit 1; }
}

# ask_secret <variable> <prompt>: like ask, but doesn't show the input
ask_secret() {
    read -rsp "$2: " "$1"
    echo
    [[ -n "${!1}" ]] || { echo "$2 must not be empty" >&2; exit 1; }
}

have_nctl=false
command -v nctl >/dev/null && have_nctl=true

echo "== Removing existing credentials"
if $have_nctl && ! nctl auth logout; then
    # Without a keyring nctl can't always log out, so remove its local files.
    # The token cache is shared with kubelogin (kubectl oidc-login).
    nctl_files=("$HOME/.kube/cache/oidc-login" "${XDG_CONFIG_HOME:-$HOME/.config}/nctl/client-secrets")
    echo "nctl couldn't log out. These would be deleted instead:" >&2
    printf '  %s\n' "${nctl_files[@]}" >&2
    read -rp "Delete them and continue? [y/N] " answer
    [[ "$answer" == [yY] ]] || exit 1
    rm -rf -- "${nctl_files[@]}"
fi

# gh can have multiple accounts on multiple hosts
accounts=$(gh auth status --json hosts --jq '.hosts | to_entries[] | .key as $host | .value[] | "\($host) \(.login)"')
while read -r host user; do
    [[ -n "$host" ]] || continue
    gh auth logout --hostname "$host" --user "$user" </dev/null
done <<< "$accounts"

remaining=$(gh auth status --json hosts --jq '[.hosts[][]] | length')
if [[ "$remaining" != 0 ]]; then
    echo "gh still has $remaining account(s) logged in, aborting" >&2
    exit 1
fi

nctl_logged_in=false
if $have_nctl; then
    echo
    echo "== nctl (project scoped API service account)"
    read -rp "Client ID (Enter to skip nctl): " client_id
fi
if [[ -n "${client_id:-}" ]]; then
    ask_secret client_secret "Client secret"
    # Only needed if nctl can't work them out from the credentials
    read -rp "Organization (Enter to skip): " organization
    read -rp "Project (Enter to skip): " project

    # Passed as environment variables, as arguments are visible in the process list
    NCTL_API_CLIENT_ID=$client_id NCTL_API_CLIENT_SECRET=$client_secret \
        nctl auth login --insecure-storage ${organization:+--organization="$organization"}
    unset client_secret
    # --force: service accounts in sub-projects may not be able to look up the project
    if [[ -n "$project" ]]; then
        nctl auth set-project --force "$project"
    fi
    nctl_logged_in=true
fi

echo
echo "== GitHub (fine-grained token, limited to the project's repository)"
echo "Create one at https://github.com/settings/personal-access-tokens/new"
ask_secret github_token "Token"
gh auth login --hostname github.com --git-protocol https --insecure-storage --with-token <<< "$github_token"
unset github_token

echo
echo "== Done"
if $nctl_logged_in; then
    nctl auth whoami
fi
gh auth status
