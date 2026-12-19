#!/usr/bin/env bash
set -euo pipefail
boris=${BORIS:-boris/zig-out/bin/boris}
profile=${1:-publication-profile.example.json}
# Boris resolves paths relative to the profile. Keep the HTML subset at the
# workspace root and leave the standalone llms.txt export in the retained plan.
html=$(mktemp .oliver-html.XXXXXXXX)
theme=$(mktemp -d .oliver-theme.XXXXXXXX)
trap 'rm -rf "$theme" "$html"' EXIT
cp -R themes/oliver/. "$theme/"
jq --arg theme "$theme" 'del(.targets[].llms) | .targets[0].theme = $theme' "$profile" > "$html"
version=$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' build.zig.zon)
test -n "$version"
sed "s/data-version>main</data-version>v$version</" themes/oliver/layouts/main.html > "$theme/layouts/main.html"
"$boris" validate --profile "$html"
"$boris" build --profile "$html" --quiet
base=$(jq -r '.publication.base_url' "$profile")
grep -Fq "property=\"og:image\" content=\"${base%/}/og-card.png\"" dist/index.html
grep -Fq 'name="twitter:card"' dist/index.html
grep -Fq "data-version>v$version<" dist/index.html
grep -Fq 'action="../assets/search.html"' dist/contracts/index.html
test -s dist/assets/search.html
test -s dist/assets/favicon.svg
test -s dist/og-card.png
test -s dist/rss.xml
"$boris" --llms --llms-path dist/llms.txt --input docs \
  --pages-base-url "$base" --pages-origin "$(jq -r '.publication.origin' "$profile")" \
  --pages-base-path "$(jq -r '.publication.base_path' "$profile")" --quiet
