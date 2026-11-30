#!/usr/bin/env bash
# Fill a directory so it is a Nix binary cache: nix-cache-info, narinfos,
# and NARs. Sign with a local secret key. Paths that cache.nixos.org
# already serves are removed afterwards; TryNix fetches those from there.
#
# A previous cache (the live GitHub Pages site) is merged in first, using
# the manifest that an earlier run wrote, so older links keep resolving.
# The merged tree is pruned down to --size-limit-mb by dropping the oldest
# paths that are not part of this publish. GitHub Pages sites are limited
# to about 1 GB.
#
#   nix/publish-github-pages-cache.sh \
#     --dest ./_site/cache \
#     --key-file ./secret.key \
#     --previous-url https://vivekhaldar.github.io/seed/cache \
#     --path /nix/store/...-seed-env
#
# The public key is printed on stdout, one line. Logs go to stderr.
# The secret file must not be inside --dest.

set -euo pipefail

dest=""
key_file=""
previous_url=""
upstream="https://cache.nixos.org"
size_limit_mb=800
paths=()

usage() {
    cat <<'EOF'
Usage: publish-github-pages-cache.sh --dest DIR --key-file FILE --path STORE_PATH [--path STORE_PATH ...]
         [--previous-url URL] [--upstream URL] [--size-limit-mb N]
EOF
}

while (($#)); do
    case "$1" in
        --dest)
            (($# >= 2)) || { echo "publish-cache: --dest requires a value" >&2; exit 2; }
            dest=$2
            shift 2
            ;;
        --key-file)
            (($# >= 2)) || { echo "publish-cache: --key-file requires a value" >&2; exit 2; }
            key_file=$2
            shift 2
            ;;
        --previous-url)
            (($# >= 2)) || { echo "publish-cache: --previous-url requires a value" >&2; exit 2; }
            previous_url=$2
            shift 2
            ;;
        --upstream)
            (($# >= 2)) || { echo "publish-cache: --upstream requires a value" >&2; exit 2; }
            upstream=$2
            shift 2
            ;;
        --size-limit-mb)
            (($# >= 2)) || { echo "publish-cache: --size-limit-mb requires a value" >&2; exit 2; }
            size_limit_mb=$2
            shift 2
            ;;
        --path)
            (($# >= 2)) || { echo "publish-cache: --path requires a value" >&2; exit 2; }
            paths+=("$2")
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "publish-cache: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$dest" || -z "$key_file" || ${#paths[@]} -eq 0 ]]; then
    usage >&2
    exit 2
fi
if [[ ! "$size_limit_mb" =~ ^[1-9][0-9]*$ ]]; then
    echo "publish-cache: --size-limit-mb must be a positive integer" >&2
    exit 2
fi
if [[ ! -f "$key_file" ]]; then
    echo "publish-cache: key file not found: $key_file" >&2
    exit 2
fi

command -v nix >/dev/null 2>&1 || { echo "publish-cache: nix is required" >&2; exit 2; }
command -v curl >/dev/null 2>&1 || { echo "publish-cache: curl is required" >&2; exit 2; }

key_file=$(readlink -f "$key_file")
mkdir -p "$dest"
dest=$(readlink -f "$dest")

case "$key_file" in
    "$dest"|"$dest"/*)
        echo "publish-cache: refusing to read the signing key from inside the cache directory" >&2
        exit 2
        ;;
esac
case "$key_file$dest" in
    *'?'*|*'&'*|*'#'*)
        echo "publish-cache: key and dest paths cannot contain ?, &, or #" >&2
        exit 2
        ;;
esac

public=$(nix key convert-secret-to-public < "$key_file")
public=${public//$'\n'/}
if [[ ! "$public" =~ ^[A-Za-z0-9._+-]+:[A-Za-z0-9+/=]+$ ]]; then
    echo "publish-cache: the key file did not yield a public key" >&2
    exit 2
fi

# A manifest entry is a relative path with no traversal.
accept_rel() {
    case "$1" in
        ""|manifest.txt|/*|*..*|*'?'*|*'&'*|*'#'*)
            return 1
            ;;
    esac
}

if [[ -n "$previous_url" ]]; then
    previous_url=${previous_url%/}
    manifest=$(mktemp)
    if curl --silent --fail --location --retry 2 --max-time 60 \
        "$previous_url/manifest.txt" -o "$manifest"; then
        echo "publish-cache: merging $previous_url" >&2
        while IFS= read -r rel || [[ -n "$rel" ]]; do
            accept_rel "$rel" || {
                echo "publish-cache: refusing manifest entry: $rel" >&2
                exit 2
            }
            mkdir -p "$dest/$(dirname "$rel")"
            if ! curl --silent --fail --location --retry 3 --max-time 300 -R \
                "$previous_url/$rel" -o "$dest/$rel"; then
                echo "publish-cache: previous cache is missing $rel" >&2
                exit 1
            fi
        done < "$manifest"
    else
        echo "publish-cache: no previous cache at $previous_url" >&2
    fi
    rm -f "$manifest"
fi

echo "publish-cache: copying ${#paths[@]} path(s) into $dest" >&2
nix copy --to "file://$dest?compression=xz&secret-key=$key_file" "${paths[@]}" >&2
rmdir "$dest/log" "$dest/realisations" "$dest/build-trace-v2" 2>/dev/null || true

declare -A keep=()
while IFS= read -r store_path; do
    hash=${store_path##*/}
    keep[${hash:0:32}]=1
done < <(nix path-info --recursive "${paths[@]}")

shopt -s nullglob
narinfos=("$dest"/*.narinfo)

# Ask the upstream cache which of these narinfos it already has, in parallel.
drop_dir=$(mktemp -d)
running=0
for narinfo in "${narinfos[@]}"; do
    digest=$(basename "$narinfo" .narinfo)
    (
        if curl --silent --fail --head --retry 2 --max-time 30 \
            "$upstream/$digest.narinfo" -o /dev/null; then
            : > "$drop_dir/$digest"
        fi
    ) &
    running=$((running + 1))
    if ((running >= 16)); then
        wait
        running=0
    fi
done
wait

drop_nar_if_unreferenced() {
    local url=$1
    local narinfo
    [[ -n "$url" ]] || return 0
    case "$url" in
        /*|*..*|*'?'*) return 0 ;;
    esac
    for narinfo in "$dest"/*.narinfo; do
        [[ -f "$narinfo" ]] || continue
        if awk -v url="$url" '$1 == "URL:" && $2 == url { found = 1 } END { exit !found }' "$narinfo"; then
            return 0
        fi
    done
    rm -f "$dest/$url"
}

dropped=0
for mark in "$drop_dir"/*; do
    [[ -e "$mark" ]] || continue
    digest=$(basename "$mark")
    narinfo="$dest/$digest.narinfo"
    [[ -f "$narinfo" ]] || continue
    url=$(awk '$1 == "URL:" { print $2; exit }' "$narinfo")
    rm -f "$narinfo"
    drop_nar_if_unreferenced "$url"
    unset "keep[$digest]" || true
    dropped=$((dropped + 1))
done
rm -rf "$drop_dir"

for store_path in "${paths[@]}"; do
    hash=${store_path##*/}
    digest=${hash:0:32}
    if [[ -f "$dest/$digest.narinfo" ]]; then
        continue
    fi
    if curl --silent --fail --head --retry 2 --max-time 30 \
        "$upstream/$digest.narinfo" -o /dev/null; then
        echo "publish-cache: $store_path is already on $upstream; not mirrored" >&2
        continue
    fi
    echo "publish-cache: $store_path was not written to the cache" >&2
    exit 1
done

dir_bytes() {
    du -sb "$dest" | awk '{ print $1 }'
}

limit=$((size_limit_mb * 1024 * 1024))
while [[ $(dir_bytes) -gt $limit ]]; do
    oldest=""
    oldest_mtime=""
    for narinfo in "$dest"/*.narinfo; do
        [[ -f "$narinfo" ]] || continue
        digest=$(basename "$narinfo" .narinfo)
        [[ -n "${keep[$digest]:-}" ]] && continue
        mtime=$(stat -c %Y "$narinfo")
        if [[ -z "$oldest" || "$mtime" -lt "$oldest_mtime" ]]; then
            oldest=$narinfo
            oldest_mtime=$mtime
        fi
    done
    if [[ -z "$oldest" ]]; then
        echo "publish-cache: warning: cache is $(dir_bytes) bytes and every path belongs to this publish" >&2
        break
    fi
    url=$(awk '$1 == "URL:" { print $2; exit }' "$oldest")
    echo "publish-cache: pruning $(basename "$oldest")" >&2
    rm -f "$oldest"
    drop_nar_if_unreferenced "$url"
done
rmdir "$dest/nar" 2>/dev/null || true

if [[ ! -f "$dest/nix-cache-info" ]]; then
    echo "publish-cache: nix copy did not write nix-cache-info" >&2
    exit 1
fi

narinfos=("$dest"/*.narinfo)
key_name=${public%%:*}
if [[ ${#narinfos[@]} -gt 0 ]]; then
    store_paths=()
    for narinfo in "${narinfos[@]}"; do
        [[ -f "$narinfo" ]] || continue
        digest=$(basename "$narinfo" .narinfo)
        if ! awk -v name="$key_name" '$1 == "Sig:" && index($2, name ":") == 1 { found = 1 } END { exit !found }' "$narinfo"; then
            if [[ -n "${keep[$digest]:-}" ]]; then
                echo "publish-cache: $narinfo is not signed by $key_name" >&2
                exit 1
            fi
            url=$(awk '$1 == "URL:" { print $2; exit }' "$narinfo")
            echo "publish-cache: dropping $(basename "$narinfo") (signed by a different key)" >&2
            rm -f "$narinfo"
            drop_nar_if_unreferenced "$url"
            continue
        fi
        store_paths+=("$(awk '$1 == "StorePath:" { print $2; exit }' "$narinfo")")
    done
    if [[ ${#store_paths[@]} -gt 0 ]]; then
        nix store verify --sigs-needed 1 \
            --extra-trusted-public-keys "$public" \
            --store "file://$dest" \
            "${store_paths[@]}" >&2
    fi
fi

find "$dest" -type f ! -name manifest.txt -printf '%P\n' | sort > "$dest/manifest.txt"

kept=0
for narinfo in "$dest"/*.narinfo; do
    [[ -f "$narinfo" ]] && kept=$((kept + 1))
done
echo "publish-cache: kept $kept narinfo(s), left $dropped path(s) on $upstream, $(dir_bytes) bytes" >&2
printf '%s\n' "$public"
