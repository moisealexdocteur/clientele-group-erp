#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

CLIENTELE_DIR=/opt/clientele/erp-preprod
CLIENTELE_COMPOSE="$CLIENTELE_DIR/compose.yaml"
CLIENTELE_ENV="$CLIENTELE_DIR/.env"
CLIENTELE_WEB=clientele-erp-preprod-web-1
CLIENTELE_IMAGE=ghcr.io/moisealexdocteur/clientele-group-erp-web:sha-a1fa5f9

[[ "$(id -u)" == 0 ]] || { echo 'Exécutez ce bloc en root sur le VPS.'; exit 1; }
for cmd in docker python3 curl flock; do
  command -v "$cmd" >/dev/null || { echo "Commande absente : $cmd"; exit 1; }
done
[[ -f "$CLIENTELE_COMPOSE" && ! -L "$CLIENTELE_COMPOSE" && -f "$CLIENTELE_ENV" && ! -L "$CLIENTELE_ENV" ]] || {
  echo 'Configuration ERP non reconnue. Aucune modification.'; exit 1;
}

exec 9>"$CLIENTELE_DIR/.clientele-portail.lock"
flock -n 9 || { echo 'Une autre opération de portail est en cours. Aucune modification.'; exit 1; }

CLIENTELE_TMP="$(mktemp -d /tmp/clientele-reprise.XXXXXXXX)"
CLIENTELE_CANDIDAT=""
CLIENTELE_RESTAURER=0
CLIENTELE_BACKUP=""
compose_erp() { docker compose --project-directory "$CLIENTELE_DIR" --env-file "$CLIENTELE_ENV" -f "$CLIENTELE_COMPOSE" "$@"; }
nettoyer() {
  local statut=$?
  trap - EXIT INT TERM HUP
  if [[ "$CLIENTELE_RESTAURER" == 1 ]]; then
    if cmp -s "$CLIENTELE_COMPOSE" "$CLIENTELE_TMP/nouveau-compose"; then
      echo 'Retour à la configuration ERP précédente.' >&2
      if cp -p -- "$CLIENTELE_BACKUP" "$CLIENTELE_COMPOSE" && compose_erp up -d --no-deps --pull never web; then
        echo 'Ancienne interface ERP rétablie.' >&2
      else
        echo "Restauration non confirmée. Sauvegarde : $CLIENTELE_BACKUP" >&2
      fi
    elif cmp -s "$CLIENTELE_COMPOSE" "$CLIENTELE_BACKUP"; then
      echo 'La configuration ERP précédente est restée en place.' >&2
    else
      echo "La configuration ERP a changé. Restauration automatique arrêtée. Sauvegarde : $CLIENTELE_BACKUP" >&2
    fi
  fi
  [[ -z "$CLIENTELE_CANDIDAT" ]] || rm -f -- "$CLIENTELE_CANDIDAT"
  rm -f -- "$CLIENTELE_TMP/nouveau-compose" "$CLIENTELE_TMP/health" "$CLIENTELE_TMP/page" "$CLIENTELE_TMP/interne" "$CLIENTELE_TMP/asset"
  rmdir -- "$CLIENTELE_TMP" 2>/dev/null || true
  exit "$statut"
}
trap nettoyer EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

echo 'Vérification de l’image déjà téléchargée.'
docker image inspect "$CLIENTELE_IMAGE" >/dev/null 2>&1 || { echo 'Image absente. Aucune modification.'; exit 1; }
CLIENTELE_TARGET_ID="$(docker image inspect --format '{{.Id}}' "$CLIENTELE_IMAGE")"
CLIENTELE_APP_IMAGE="$(docker inspect --format '{{.Config.Image}}' clientele-erp-preprod-app-1)"
case "$CLIENTELE_APP_IMAGE" in
  ghcr.io/moisealexdocteur/clientele-group-erp-app:sha-ca477fb|ghcr.io/moisealexdocteur/clientele-group-erp-app:sha-11c3f27|ghcr.io/moisealexdocteur/clientele-group-erp-app:sha-a1fa5f9) ;;
  *)
    echo "Version de l’API active : $CLIENTELE_APP_IMAGE"
    echo 'Compatibilité de l’API à vérifier. Aucune modification.'
    exit 1
    ;;
esac
if ! docker run --rm --network none --read-only --pull never --entrypoint sh "$CLIENTELE_IMAGE" -c \
  "grep -RqF 'webmail.clientelegroup.tech' /var/www/public/assets"; then
  echo 'Le lien webmail est absent de l’image. Aucune modification.'
  exit 1
fi
CLIENTELE_ASSET="$(docker run --rm --network none --read-only --pull never --entrypoint sh "$CLIENTELE_IMAGE" -c \
  "grep -RlF 'webmail.clientelegroup.tech' /var/www/public/assets | head -n 1")"
[[ "$CLIENTELE_ASSET" == /var/www/public/assets/* && "$CLIENTELE_ASSET" != *'..'* && "$CLIENTELE_ASSET" != *$'\n'* ]] || {
  echo 'Fichier de l’interface non reconnu. Aucune modification.'; exit 1;
}
CLIENTELE_ASSET_URL="${CLIENTELE_ASSET#/var/www/public}"

api_ok() {
  curl --noproxy '*' -fsS --connect-timeout 2 --max-time 5 \
    --resolve preprod.erp.clientelegroup.tech:443:127.0.0.1 \
    https://preprod.erp.clientelegroup.tech/api/health -o "$CLIENTELE_TMP/health" 2>/dev/null && \
    python3 - "$CLIENTELE_TMP/health" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding='utf-8') as f:
        data = json.load(f)
    if data.get('status') != 'ok' or data.get('service') != 'clientele-group-erp-api':
        raise ValueError('health')
except (ValueError, OSError, AttributeError):
    sys.exit(1)
PY
}
if ! api_ok; then
  echo 'L’API ERP actuelle ne répond pas comme attendu. Aucune modification.'
  exit 1
fi

CLIENTELE_CANDIDAT="$(mktemp "$CLIENTELE_DIR/.compose-portail-reprise.XXXXXXXX.yaml")"
python3 - "$CLIENTELE_DIR" "$CLIENTELE_COMPOSE" "$CLIENTELE_ENV" "$CLIENTELE_CANDIDAT" "$CLIENTELE_IMAGE" <<'PY'
import copy, json, re, subprocess, sys
from pathlib import Path
directory, source, env, candidate = map(Path, sys.argv[1:5])
image = sys.argv[5]
text = source.read_text(encoding='utf-8')
start = re.search(r'(?m)^  web:\s*(?:#.*)?$', text)
if not start:
    raise SystemExit('Service web introuvable. Aucune modification.')
end = re.search(r'(?m)^(?:  [A-Za-z0-9_-]+:|[A-Za-z][A-Za-z0-9_-]*:)', text[start.end():])
stop = start.end() + end.start() if end else len(text)
block = text[start.end():stop]
pattern = re.compile(r'(?m)^(    image:\s*)[^\r\n]+$')
if len(pattern.findall(block)) != 1:
    raise SystemExit('Image web inattendue. Aucune modification.')
candidate.write_text(text[:start.end()] + pattern.sub(lambda m: m[1] + image, block, count=1) + text[stop:], encoding='utf-8')
def config(path):
    cmd = ['docker', 'compose', '--project-directory', str(directory), '--env-file', str(env), '-f', str(path), 'config', '--format', 'json']
    return json.loads(subprocess.run(cmd, check=True, capture_output=True, text=True).stdout)
try:
    old, new = config(source), config(candidate)
    current = json.loads(subprocess.run(['docker', 'inspect', 'clientele-erp-preprod-web-1'], check=True, capture_output=True, text=True).stdout)[0]
    web = old['services']['web']
    if current['State']['Running'] is not True or current['Config']['Image'] != web['image']:
        raise ValueError('service ou image')
    if not web['image'].startswith('ghcr.io/moisealexdocteur/clientele-group-erp-web:'):
        raise ValueError('image')
    subprocess.run(['docker', 'image', 'inspect', web['image']], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    labels = {k: str(v) for k, v in web.get('labels', {}).items() if k.startswith('traefik.')}
    active_labels = {k: v for k, v in current['Config']['Labels'].items() if k.startswith('traefik.')}
    networks = {old['networks'][key]['name'] for key in web.get('networks', {})}
    if labels != active_labels or networks != set(current['NetworkSettings']['Networks']):
        raise ValueError('routage ou réseaux')
    expected = copy.deepcopy(old)
    expected['services']['web']['image'] = image
    if expected != new:
        raise ValueError('autre modification')
except (KeyError, ValueError, json.JSONDecodeError, subprocess.SubprocessError) as err:
    raise SystemExit('Configuration active différente (' + str(err) + '). Aucune modification.')
PY

CLIENTELE_BACKUP="$(mktemp "$CLIENTELE_DIR/compose.yaml.before-reprise.XXXXXXXX.bak")"
cp -p -- "$CLIENTELE_COMPOSE" "$CLIENTELE_BACKUP"
chmod --reference="$CLIENTELE_COMPOSE" "$CLIENTELE_CANDIDAT"
chown --reference="$CLIENTELE_COMPOSE" "$CLIENTELE_CANDIDAT"
cp -p -- "$CLIENTELE_CANDIDAT" "$CLIENTELE_TMP/nouveau-compose"
CLIENTELE_RESTAURER=1
mv -f -- "$CLIENTELE_CANDIDAT" "$CLIENTELE_COMPOSE"
CLIENTELE_CANDIDAT=""
echo 'Activation de la nouvelle interface ERP.'
compose_erp up -d --no-deps --pull never web

CLIENTELE_RESULTAT='En attente du routage HTTPS.'
for tentative in {1..20}; do
  if [[ "$(docker inspect --format '{{.Image}}' "$CLIENTELE_WEB" 2>/dev/null || true)" != "$CLIENTELE_TARGET_ID" ]]; then
    CLIENTELE_RESULTAT='La nouvelle image ERP n’est pas active.'
  elif ! api_ok; then
    CLIENTELE_RESULTAT='L’API ERP ne répond pas comme attendu.'
  elif ! docker exec "$CLIENTELE_WEB" cat /var/www/public/index.html >"$CLIENTELE_TMP/interne"; then
    CLIENTELE_RESULTAT='Lecture de l’interface dans le conteneur impossible.'
  elif ! curl --noproxy '*' -fsS --connect-timeout 2 --max-time 5 \
    --resolve preprod.erp.clientelegroup.tech:443:127.0.0.1 \
    https://preprod.erp.clientelegroup.tech/connexion -o "$CLIENTELE_TMP/page" 2>/dev/null || \
    ! cmp -s "$CLIENTELE_TMP/interne" "$CLIENTELE_TMP/page"; then
    CLIENTELE_RESULTAT='Le routage HTTPS ne présente pas la nouvelle interface ERP.'
  elif ! curl --noproxy '*' -fsS --connect-timeout 2 --max-time 5 \
    --resolve preprod.erp.clientelegroup.tech:443:127.0.0.1 \
    "https://preprod.erp.clientelegroup.tech$CLIENTELE_ASSET_URL" -o "$CLIENTELE_TMP/asset" 2>/dev/null || \
    ! grep -qF 'webmail.clientelegroup.tech' "$CLIENTELE_TMP/asset"; then
    CLIENTELE_RESULTAT='Le fichier contenant le lien webmail n’est pas servi correctement.'
  else
    CLIENTELE_RESTAURER=0
    echo 'Nouvelle interface ERP et lien webmail confirmés.'
    echo "Sauvegarde ERP : $CLIENTELE_BACKUP"
    echo 'La messagerie et les données ERP n’ont pas été modifiées.'
    exit 0
  fi
  sleep 3
done
echo "Vérification impossible : $CLIENTELE_RESULTAT" >&2
exit 1
