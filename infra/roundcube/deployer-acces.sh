#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

CLIENTELE_REVISION="${1:-}"
[[ "$CLIENTELE_REVISION" =~ ^[0-9a-f]{40}$ ]] || { echo 'Commit Git complet requis.'; exit 1; }
[[ "$(id -u)" -eq 0 ]] || { echo 'Exécutez cette commande en root sur le VPS.'; exit 1; }
for outil in docker curl python3 sha256sum runuser; do
  command -v "$outil" >/dev/null || { echo "Commande absente : $outil"; exit 1; }
done

CLIENTELE_DIR=/opt/clientele/webmail
CLIENTELE_COMPOSE="$CLIENTELE_DIR/compose.yaml"
CLIENTELE_CONFIG="$CLIENTELE_DIR/config/zz-clientele-portail.php"
CLIENTELE_PARENT="$CLIENTELE_DIR/plugins"
CLIENTELE_PLUGIN="$CLIENTELE_PARENT/clientele_portail"
CLIENTELE_ERP_DIR=/opt/clientele/erp-preprod
CLIENTELE_ERP_COMPOSE="$CLIENTELE_ERP_DIR/compose.yaml"
CLIENTELE_ERP_ENV="$CLIENTELE_ERP_DIR/.env"
CLIENTELE_IMAGE="ghcr.io/moisealexdocteur/clientele-group-erp-web:sha-${CLIENTELE_REVISION:0:7}"
[[ -f "$CLIENTELE_COMPOSE" && ! -L "$CLIENTELE_COMPOSE" && -d "$CLIENTELE_DIR/config" ]] || {
  echo 'Installation du webmail introuvable ou inattendue. Aucune modification.'; exit 1;
}
[[ ! -L "$CLIENTELE_DIR/config" && ! -L "$CLIENTELE_PARENT" && ! -L "$CLIENTELE_PLUGIN" && ! -L "$CLIENTELE_CONFIG" ]] || {
  echo 'Chemin de webmail inattendu. Aucune modification.'; exit 1;
}
for conteneur in clientele-webmail clientele-mail-stalwart clientele-traefik clientele-erp-preprod-web-1; do
  [[ "$(docker inspect --format '{{.State.Running}}' "$conteneur" 2>/dev/null || true)" == true ]] || {
    echo "Conteneur arrêté : $conteneur. Aucune modification."; exit 1;
  }
done
CLIENTELE_MONTAGE="$(docker inspect --format '{{range .Mounts}}{{if eq .Destination "/var/roundcube/config"}}{{.Source}}{{end}}{{end}}' clientele-webmail)"
[[ "$CLIENTELE_MONTAGE" == "$CLIENTELE_DIR/config" ]] || {
  echo 'Configuration du webmail non reconnue. Aucune modification.'; exit 1;
}
[[ -f "$CLIENTELE_ERP_COMPOSE" && ! -L "$CLIENTELE_ERP_COMPOSE" && -f "$CLIENTELE_ERP_ENV" && ! -L "$CLIENTELE_ERP_ENV" ]] || {
  echo 'Configuration de préproduction introuvable. Aucune modification.'; exit 1;
}
if ! ( : < /dev/tty ) 2>/dev/null; then
  echo 'Un terminal interactif est requis pour le jeton GitHub.'; exit 1
fi

CLIENTELE_TMP="$(mktemp -d /tmp/clientele-portail.XXXXXXXX)"
CLIENTELE_CANDIDAT=''
CLIENTELE_STAGING=''
CLIENTELE_ERP_CANDIDAT=''
CLIENTELE_TOKEN=''
nettoyer() {
  [[ -z "$CLIENTELE_CANDIDAT" ]] || rm -f -- "$CLIENTELE_CANDIDAT"
  [[ -z "$CLIENTELE_ERP_CANDIDAT" ]] || rm -f -- "$CLIENTELE_ERP_CANDIDAT"
  if [[ -n "$CLIENTELE_STAGING" && -d "$CLIENTELE_STAGING" ]]; then
    rm -f -- "$CLIENTELE_STAGING/clientele_portail.php" "$CLIENTELE_STAGING/clientele_portail.css"
    rmdir -- "$CLIENTELE_STAGING" 2>/dev/null || true
  fi
  rm -f -- "$CLIENTELE_TMP/clientele_portail.php" "$CLIENTELE_TMP/clientele_portail.css" \
    "$CLIENTELE_TMP/config.php" "$CLIENTELE_TMP/page.html" "$CLIENTELE_TMP/compose.new" \
    "$CLIENTELE_TMP/erp.new" "$CLIENTELE_TMP/pull.log" "$CLIENTELE_TMP/health.json"
  rm -f -- "$CLIENTELE_TMP/docker-auth/config.json"
  rmdir -- "$CLIENTELE_TMP/docker-auth" 2>/dev/null || true
  rmdir -- "$CLIENTELE_TMP" 2>/dev/null || true
  unset CLIENTELE_TOKEN
}
trap nettoyer EXIT

CLIENTELE_BASE="https://raw.githubusercontent.com/moisealexdocteur/clientele-group-erp/$CLIENTELE_REVISION/infra/roundcube/clientele_portail"
for fichier in clientele_portail.php clientele_portail.css; do
  curl -fsSL --proto '=https' --connect-timeout 8 --max-time 30 \
    "$CLIENTELE_BASE/$fichier" -o "$CLIENTELE_TMP/$fichier"
done
printf '%s  %s\n' '20c71c8fe1b50bb7f635a6065849b17e2bbbee47111fa0b0a92302e63ad02978' \
  "$CLIENTELE_TMP/clientele_portail.php" | sha256sum -c --status || { echo 'Plugin incomplet.'; exit 1; }
printf '%s  %s\n' 'ec036af373014bbb2abb88b4e2e96ea644aa3f77c7154365f1d16b441f060b9a' \
  "$CLIENTELE_TMP/clientele_portail.css" | sha256sum -c --status || { echo 'Style incomplet.'; exit 1; }

tee "$CLIENTELE_TMP/config.php" >/dev/null <<'PHP'
<?php
$config['plugins'] = array_values(array_unique(array_merge(
    (array) ($config['plugins'] ?? []), ['clientele_portail']
)));
PHP
docker exec -i clientele-webmail php -l < "$CLIENTELE_TMP/clientele_portail.php" >/dev/null
docker exec -i clientele-webmail php -l < "$CLIENTELE_TMP/config.php" >/dev/null
if [[ -e "$CLIENTELE_CONFIG" ]] && ! cmp -s "$CLIENTELE_CONFIG" "$CLIENTELE_TMP/config.php"; then
  echo 'Une configuration de portail différente existe déjà. Aucune modification.'; exit 1
fi
if [[ -e "$CLIENTELE_PLUGIN" ]]; then
  [[ -d "$CLIENTELE_PLUGIN" ]] && \
    cmp -s "$CLIENTELE_PLUGIN/clientele_portail.php" "$CLIENTELE_TMP/clientele_portail.php" && \
    cmp -s "$CLIENTELE_PLUGIN/clientele_portail.css" "$CLIENTELE_TMP/clientele_portail.css" || {
      echo 'Un plugin différent existe déjà. Aucune modification.'; exit 1;
    }
fi

CLIENTELE_CANDIDAT="$(mktemp "$CLIENTELE_DIR/.compose-portail.XXXXXXXX.yaml")"
python3 - "$CLIENTELE_COMPOSE" "$CLIENTELE_CANDIDAT" <<'PY'
from pathlib import Path
import sys
source, destination = map(Path, sys.argv[1:])
text = source.read_text(encoding='utf-8')
anchor = '      - ./config:/var/roundcube/config:ro'
mount = '      - ./plugins/clientele_portail:/var/www/html/plugins/clientele_portail:ro'
if text.count(anchor) != 1:
    raise SystemExit('Montage de configuration inattendu. Aucune modification.')
if text.count(mount) > 1 or ('clientele_portail' in text and mount not in text):
    raise SystemExit('Montage du plugin inattendu. Aucune modification.')
if mount not in text:
    text = text.replace(anchor, anchor + '\n' + mount, 1)
destination.write_text(text, encoding='utf-8')
PY
docker compose --project-directory "$CLIENTELE_DIR" -f "$CLIENTELE_CANDIDAT" config -q

CLIENTELE_ERP_CANDIDAT="$(mktemp "$CLIENTELE_ERP_DIR/.compose-portail.XXXXXXXX.yaml")"
python3 - "$CLIENTELE_ERP_DIR" "$CLIENTELE_ERP_COMPOSE" "$CLIENTELE_ERP_ENV" "$CLIENTELE_ERP_CANDIDAT" "$CLIENTELE_IMAGE" <<'PY'
import copy, json, re, subprocess, sys
from pathlib import Path

directory, source, env, candidate = map(Path, sys.argv[1:5])
image = sys.argv[5]
text = source.read_text(encoding='utf-8')
start = re.search(r'(?m)^  web:\s*(?:#.*)?$', text)
if not start:
    raise SystemExit('Service web ERP introuvable. Aucune modification.')
end = re.search(r'(?m)^(?:  [A-Za-z0-9_-]+:|[A-Za-z][A-Za-z0-9_-]*:)', text[start.end():])
block_end = start.end() + end.start() if end else len(text)
block = text[start.end():block_end]
pattern = re.compile(r'(?m)^(    image:\s*)[^\r\n]+$')
if len(pattern.findall(block)) != 1:
    raise SystemExit('Image web ERP inattendue. Aucune modification.')
updated = text[:start.end()] + pattern.sub(lambda match: match[1] + image, block, count=1) + text[block_end:]
candidate.write_text(updated, encoding='utf-8')

def config(path):
    cmd = ['docker', 'compose', '--project-directory', str(directory), '--env-file', str(env),
           '-f', str(path), 'config', '--format', 'json']
    return json.loads(subprocess.run(cmd, check=True, capture_output=True, text=True).stdout)

try:
    old, new = config(source), config(candidate)
    current = json.loads(subprocess.run(['docker', 'inspect', 'clientele-erp-preprod-web-1'],
                         check=True, capture_output=True, text=True).stdout)[0]
    web = old['services']['web']
    if not web['image'].startswith('ghcr.io/moisealexdocteur/clientele-group-erp-web:'):
        raise ValueError('image')
    if current['Config']['Image'] != web['image']:
        raise ValueError('image active')
    expected_labels = {k: str(v) for k, v in web.get('labels', {}).items() if k.startswith('traefik.')}
    active_labels = {k: v for k, v in current['Config']['Labels'].items() if k.startswith('traefik.')}
    if expected_labels != active_labels:
        raise ValueError('routage')
    networks = {old['networks'][key]['name'] for key in web.get('networks', {})}
    if networks != set(current['NetworkSettings']['Networks']):
        raise ValueError('réseaux')
    expected = copy.deepcopy(old)
    expected['services']['web']['image'] = image
    if expected != new:
        raise ValueError('autre modification')
except (KeyError, ValueError, json.JSONDecodeError, subprocess.SubprocessError):
    raise SystemExit('Configuration active ERP inattendue. Aucune modification.')
PY

if ! docker image inspect "$CLIENTELE_IMAGE" >/dev/null 2>&1; then
  echo 'Récupération de la nouvelle interface ERP.'
  if ! runuser -l clientele-deploy -s /bin/bash -c "docker pull $CLIENTELE_IMAGE" </dev/tty; then
    echo 'Le registre demande le jeton GitHub habituel, avec accès read:packages.'
    read -r -s -p 'Jeton GitHub : ' CLIENTELE_TOKEN </dev/tty
    printf '\n'
    [[ -n "$CLIENTELE_TOKEN" ]] || { echo 'Jeton absent. Aucune modification.'; exit 1; }
    mkdir -m 0700 "$CLIENTELE_TMP/docker-auth"
    printf '%s' "$CLIENTELE_TOKEN" | docker --config "$CLIENTELE_TMP/docker-auth" login ghcr.io \
      --username moisealexdocteur --password-stdin >/dev/null
    unset CLIENTELE_TOKEN
    docker --config "$CLIENTELE_TMP/docker-auth" pull "$CLIENTELE_IMAGE"
  fi
fi

[[ -d "$CLIENTELE_PARENT" ]] || mkdir -m 0755 -- "$CLIENTELE_PARENT"
if [[ ! -e "$CLIENTELE_PLUGIN" ]]; then
  CLIENTELE_STAGING="$(mktemp -d "$CLIENTELE_PARENT/.clientele-portail.XXXXXXXX")"
  chmod 0755 "$CLIENTELE_STAGING"
  install -m 0644 "$CLIENTELE_TMP/clientele_portail.php" "$CLIENTELE_STAGING/clientele_portail.php"
  install -m 0644 "$CLIENTELE_TMP/clientele_portail.css" "$CLIENTELE_STAGING/clientele_portail.css"
  mv -T -- "$CLIENTELE_STAGING" "$CLIENTELE_PLUGIN"
  CLIENTELE_STAGING=''
fi
CLIENTELE_NOUVELLE_CONFIG=0
if [[ ! -e "$CLIENTELE_CONFIG" ]]; then
  install -m 0644 "$CLIENTELE_TMP/config.php" "$CLIENTELE_CONFIG"
  CLIENTELE_NOUVELLE_CONFIG=1
fi
CLIENTELE_BACKUP="$(mktemp "$CLIENTELE_DIR/compose.yaml.before-portail.XXXXXXXX.bak")"
cp -p -- "$CLIENTELE_COMPOSE" "$CLIENTELE_BACKUP"
chmod --reference="$CLIENTELE_COMPOSE" "$CLIENTELE_CANDIDAT"
chown --reference="$CLIENTELE_COMPOSE" "$CLIENTELE_CANDIDAT"
cp -p -- "$CLIENTELE_CANDIDAT" "$CLIENTELE_TMP/compose.new"
mv -f -- "$CLIENTELE_CANDIDAT" "$CLIENTELE_COMPOSE"
CLIENTELE_CANDIDAT=''

compose_webmail() { docker compose --project-directory "$CLIENTELE_DIR" -f "$CLIENTELE_COMPOSE" "$@"; }
restaurer_webmail() {
  echo 'Restauration de la configuration précédente du webmail.' >&2
  if ! cmp -s "$CLIENTELE_COMPOSE" "$CLIENTELE_TMP/compose.new"; then
    echo 'La configuration a changé entre-temps. Restauration automatique annulée.' >&2
    return 1
  fi
  cp -p -- "$CLIENTELE_BACKUP" "$CLIENTELE_COMPOSE"
  if [[ "$CLIENTELE_NOUVELLE_CONFIG" == 1 && -f "$CLIENTELE_CONFIG" ]]; then
    CLIENTELE_DISABLED="$(mktemp "$CLIENTELE_DIR/config/portail-desactive.XXXXXXXX.bak")"
    mv -f -- "$CLIENTELE_CONFIG" "$CLIENTELE_DISABLED"
  fi
  compose_webmail up -d --no-deps --pull never webmail || true
}

echo 'Activation du lien ERP dans le webmail.'
if ! compose_webmail up -d --no-deps --pull never webmail; then
  restaurer_webmail
  echo 'Le webmail n’a pas pu être mis à jour. ERP non modifié.' >&2
  exit 1
fi

CLIENTELE_OK=0
for tentative in 1 2 3 4 5 6 7 8 9 10; do
  if curl --noproxy '*' -fsS --connect-timeout 2 --max-time 4 \
    --resolve webmail.clientelegroup.tech:443:127.0.0.1 \
    https://webmail.clientelegroup.tech/ -o "$CLIENTELE_TMP/page.html" 2>/dev/null && \
    grep -Fq 'clientele-erp-login' "$CLIENTELE_TMP/page.html"; then
    CLIENTELE_OK=1
    break
  fi
  sleep 3
done
if [[ "$CLIENTELE_OK" != 1 ]]; then
  restaurer_webmail
  echo 'Lien du webmail non confirmé. Configuration précédente restaurée. ERP non modifié.' >&2
  exit 1
fi
echo "Lien du webmail activé. Sauvegarde : $CLIENTELE_BACKUP"

echo 'Mise à jour de l’interface ERP uniquement.'
CLIENTELE_ERP_BACKUP="$(mktemp "$CLIENTELE_ERP_DIR/compose.yaml.before-portail.XXXXXXXX.bak")"
cp -p -- "$CLIENTELE_ERP_COMPOSE" "$CLIENTELE_ERP_BACKUP"
chmod --reference="$CLIENTELE_ERP_COMPOSE" "$CLIENTELE_ERP_CANDIDAT"
chown --reference="$CLIENTELE_ERP_COMPOSE" "$CLIENTELE_ERP_CANDIDAT"
cp -p -- "$CLIENTELE_ERP_CANDIDAT" "$CLIENTELE_TMP/erp.new"
mv -f -- "$CLIENTELE_ERP_CANDIDAT" "$CLIENTELE_ERP_COMPOSE"
CLIENTELE_ERP_CANDIDAT=''
compose_erp() { docker compose --project-directory "$CLIENTELE_ERP_DIR" --env-file "$CLIENTELE_ERP_ENV" -f "$CLIENTELE_ERP_COMPOSE" "$@"; }
restaurer_erp() {
  if ! cmp -s "$CLIENTELE_ERP_COMPOSE" "$CLIENTELE_TMP/erp.new"; then
    echo 'Configuration ERP modifiée entre-temps. Restauration automatique annulée.' >&2
    return 1
  fi
  cp -p -- "$CLIENTELE_ERP_BACKUP" "$CLIENTELE_ERP_COMPOSE"
  compose_erp up -d --no-deps --pull never web || true
}
if ! compose_erp up -d --no-deps --pull never web; then
  restaurer_erp
  echo 'Mise à jour ERP non confirmée. Configuration précédente restaurée.' >&2
  exit 1
fi
CLIENTELE_ERP_OK=0
for tentative in 1 2 3 4 5 6 7 8 9 10; do
  if curl --noproxy '*' -fsS --connect-timeout 2 --max-time 4 \
    --resolve preprod.erp.clientelegroup.tech:443:127.0.0.1 \
    https://preprod.erp.clientelegroup.tech/api/health -o "$CLIENTELE_TMP/health.json" 2>/dev/null && \
    grep -Fq 'clientele-group-erp-api' "$CLIENTELE_TMP/health.json" && \
    docker exec clientele-erp-preprod-web-1 sh -c \
      "grep -Rq 'webmail.clientelegroup.tech' /var/www/public/assets"; then
    CLIENTELE_ERP_OK=1
    break
  fi
  sleep 3
done
if [[ "$CLIENTELE_ERP_OK" != 1 ]]; then
  restaurer_erp
  echo 'Interface ERP non confirmée. Configuration précédente restaurée.' >&2
  exit 1
fi
echo "Sauvegarde ERP : $CLIENTELE_ERP_BACKUP"
echo 'Raccourcis installés. Les identifiants des deux services restent distincts.'
