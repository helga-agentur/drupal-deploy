#!/usr/bin/env bash
# Use a disposable Composer project and real Drupal scaffold. Only the two
# local tags exist in the test repository. Composer needs access to the
# scaffold and YAML packages, either cached or from their repositories.
set -euo pipefail

package_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export COMPOSER_NO_INTERACTION=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
mkdir "$work/package" "$work/project"
cd "$work/package"
cp -R "$package_dir"/{composer.json,src,scaffold} .
git init -q
echo '# First test version' >>scaffold/release.yml
git add .
git -c commit.gpgSign=false commit -qm first
git -c tag.gpgSign=false tag v0.9.0

cd "$work/project"
git init -q
printf '/vendor/\n/drush/sites/*.site.yml\n' >.gitignore
cp "$package_dir/examples/deploy-decoupled.yml" deploy.yml
jq --arg repo "$work/package" '.repositories[0].url = $repo' >composer.json <<'JSON'
{
  "name": "example/project",
  "repositories": [{"type": "vcs", "url": "../package"}],
  "require": {"helga-agentur/drupal-deploy": "~0.9"},
  "config": {"allow-plugins": {"drupal/core-composer-scaffold": true}},
  "extra": {"drupal-scaffold": {
    "locations": {"web-root": "web/"},
    "allowed-packages": ["helga-agentur/drupal-deploy"]
  }},
  "scripts": {
    "drush-aliases": "Helga\\Deploy\\Composer\\DrushAliases::generate",
    "post-install-cmd": ["@existing", "@drush-aliases"],
    "post-update-cmd": ["@existing", "@drush-aliases"],
    "existing": "@php -r \"file_put_contents('existing.log', 'x', FILE_APPEND);\""
  }
}
JSON
workflow=.github/workflows/release.yml
sites=drush/sites
composer update --no-audit
cmp "$workflow" ../package/scaffold/release.yml
grep -q '^# Generated from deploy.yml' "$sites/self.site.yml"
grep -Fq "/home/example-production-backend/project/web" "$sites/self.site.yml"
grep -Fq "$(pwd -P)/web" "$sites/self.site.yml"
if grep -q 'frontend' "$sites/self.site.yml"; then
  echo "Unexpected app website in the Drush aliases."
  exit 1
fi
if [ -f .github/workflows/.gitignore ]; then
  grep -vx '/release.yml' .github/workflows/.gitignore >../ignore || true
  mv ../ignore .github/workflows/.gitignore
  [ -s .github/workflows/.gitignore ] || rm .github/workflows/.gitignore
fi
git add .gitignore composer.json composer.lock deploy.yml "$workflow"
git -c commit.gpgSign=false commit -qm project

cp "$package_dir/scaffold/release.yml" ../package/scaffold/
git -C ../package -c commit.gpgSign=false commit -qam second
git -C ../package -c tag.gpgSign=false tag v0.10.0
rm "$sites/self.site.yml"
composer update helga-agentur/drupal-deploy
jq -e --arg sha "$(git -C ../package rev-parse HEAD)" '
  any(.packages[]; .name == "helga-agentur/drupal-deploy" and .version == "v0.10.0" and .source.reference == $sha)' composer.lock >/dev/null
cmp "$workflow" "$package_dir/scaffold/release.yml"
test -f "$sites/self.site.yml"
git add composer.lock "$workflow"
git -c commit.gpgSign=false commit -qm update

# Simulate a clean production install, then repair stale scaffold content.
rm -rf vendor "$sites"
composer install --no-dev --optimize-autoloader
test -f "$sites/self.site.yml"
git diff --exit-code HEAD
test ! -e .github/workflows/.gitignore
echo 'drift' >"$workflow"
composer install --no-dev --optimize-autoloader
git diff --exit-code HEAD
test "$(cat existing.log)" = xxxx

echo '# handwritten' >"$sites/manual.site.yml"
cp "$package_dir/examples/deploy.yml" deploy.yml
composer drush-aliases
test ! -e "$sites/self.site.yml"
test -f "$sites/two.site.yml"
grep -Fq '/home/example-one-production/web/web' "$sites/one.site.yml"
grep -q '^# handwritten' "$sites/manual.site.yml"
cat >deploy.yml <<'YAML'
docroot: public
x-site: &site
  name: demo
  host: h.example
  user: demo
  path: project/source
  url: https://demo.example
environments:
  local:
    drupal: [{name: demo, url: 'https://demo.ddev.site'}]
  staging:
    drupal: [{name: demo, host: h.example, user: stage}]
  integration:
    drupal:
      - <<: *site
        url: null
  production:
    docroot: nested/web
    drupal:
      - <<: *site
YAML
composer drush-aliases
grep -Fq "$(pwd -P)/public" "$sites/demo.site.yml"
grep -Fq '/home/demo/project/source/nested/web' "$sites/demo.site.yml"
test ! -e "$sites/one.site.yml"

# Missing and explicitly cleared remote URLs must omit the uri key.
php <<'PHP'
<?php
require 'vendor/autoload.php';
$aliases = Symfony\Component\Yaml\Yaml::parseFile('drush/sites/demo.site.yml');
if ($aliases['staging'] != ['host' => 'h.example', 'user' => 'stage', 'root' => '/home/stage/web/public']
    || $aliases['integration'] != ['host' => 'h.example', 'user' => 'demo', 'root' => '/home/demo/project/source/public']
    || $aliases['local']['uri'] !== 'https://demo.ddev.site'
    || $aliases['production']['uri'] !== 'https://demo.example') {
    throw new RuntimeException('Unexpected aliases for sites with and without URLs.');
}
PHP

# Alias errors warn without breaking Composer or deleting previous files.
cp "$sites/demo.site.yml" ../before
cp deploy.yml ../valid.yml
warns() {
  composer "$@" >../output 2>&1
  grep -q 'Drush aliases from deploy.yml could not be updated' ../output
  cmp ../before "$sites/demo.site.yml"
}
echo 'invalid: [' >deploy.yml
warns install --no-dev
sed 's/name: demo, url: .*/name: demo}]/' ../valid.yml >deploy.yml
warns drush-aliases
grep -q 'Set a Drupal url for demo in local' ../output
for invalid in "''" 'false' 'ftp://demo.example'; do
  sed "s|url: null|url: $invalid|" ../valid.yml >deploy.yml
  warns drush-aliases
  grep -q 'Set a Drupal url for demo in integration' ../output
done
cp ../valid.yml deploy.yml
echo '      - <<: *site' >>deploy.yml
warns drush-aliases
sed 's/name: demo/name: ..\/outside/' ../valid.yml >deploy.yml
warns drush-aliases
test ! -e drush/outside.site.yml
sed 's/name: demo/name: manual/' ../valid.yml >deploy.yml
warns drush-aliases
grep -q '^# handwritten' "$sites/manual.site.yml"
sed 's/name: demo/name: link/' ../valid.yml >deploy.yml
ln -s manual.site.yml "$sites/link.site.yml"
warns drush-aliases
test -L "$sites/link.site.yml"
echo "Composer install, targeted update, scaffold and Drush alias checks passed."
