#!/usr/bin/env bash
# Installe le relais RustRouter sur un serveur Linux (décision 0029). RustRouter prépare la
# ligne à coller : « Liaisons », « Créer mon relais ».
#
#   … | sudo bash -s -- --domaine relais.exemple.fr --proprietaire rrproprio1.…
#   … | sudo bash -s -- --desinstaller
#
# Relancée, elle met le relais à jour sans toucher à ses accès ni à son certificat.
# --mise-a-jour-auto : versions signées installées chaque nuit ; --sans-mise-a-jour-auto l'arrête.
set -euo pipefail

# Remplis à la publication : adresse du programme et son empreinte.
URL_PROGRAMME="${RUSTROUTER_RELAIS_URL:-https://raw.githubusercontent.com/demidias/rustrouter-relais/main/0.7.3/rustrouter-relais-0.7.3-x86_64-linux.tar.gz}"
SHA256="${RUSTROUTER_RELAIS_SHA256:-c59452f5206d3895db662e846fe2f3f26c7de67656620cfd350c45a6425fcfab}"

NOM=rustrouter-relais
PROGRAMME=/usr/local/bin/$NOM
REGLAGES=/etc/$NOM.env
UNITE=/etc/systemd/system/$NOM.service
DONNEES=/var/lib/$NOM
OUTILS=/usr/local/lib/$NOM
MAJ=/etc/systemd/system/$NOM-maj

ok() { printf '✓ %s\n' "$*"; }
attention() { printf '! %s\n' "$*"; }
erreur() { printf '✗ %s\n' "$*" >&2; exit 1; }

# Tout est dans une fonction : un téléchargement coupé n'exécute rien.
principal() {
domaine='' proprietaire='' ecoute='0.0.0.0:443' fichier='' unite='' annuaire='' autorite='' retrait=non maj=inchangee
while [ $# -gt 0 ]; do
  case "$1" in
    --domaine) domaine="${2:?}"; shift 2 ;;
    --proprietaire) proprietaire="${2:?}"; shift 2 ;;
    --ecoute) ecoute="${2:?}"; shift 2 ;;
    # Sans téléchargement : programme et unité déjà sur ce serveur.
    --programme) fichier="${2:?}"; shift 2 ;;
    --unite) unite="${2:?}"; shift 2 ;;
    # Autre autorité que Let's Encrypt.
    --annuaire) annuaire="${2:?}"; shift 2 ;;
    --autorite) autorite="${2:?}"; shift 2 ;;
    --mise-a-jour-auto) maj=oui; shift ;;
    --sans-mise-a-jour-auto) maj=non; shift ;;
    --desinstaller) retrait=oui; shift ;;
    *) erreur "option inconnue : $1" ;;
  esac
done

[ "$(id -u)" = 0 ] || erreur "à lancer en administrateur : ajoutez sudo devant bash"
[ -d /run/systemd/system ] || erreur "ce serveur n'utilise pas systemd : installation impossible ici"

if [ "$retrait" = oui ]; then
  systemctl disable --now $NOM-maj.timer $NOM 2>/dev/null || true
  rm -f "$PROGRAMME" "$REGLAGES" "$UNITE" "$MAJ.service" "$MAJ.timer"
  rm -rf "$OUTILS" "$DONNEES-maj"
  systemctl daemon-reload
  ok "Relais désinstallé"
  attention "Accès et certificat gardés dans $DONNEES : supprimez ce dossier s'ils ne servent plus"
  exit 0
fi

# Ces valeurs vont dans un fichier de réglages : rien d'autre que ce qui est attendu.
[[ "$domaine" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] \
  || erreur "--domaine attendu, par exemple relais.exemple.fr"
[[ "$proprietaire" =~ ^rrproprio1\.[0-9a-f]{64}$ ]] \
  || erreur "--proprietaire attendu : copiez la ligne entière depuis RustRouter"
# Crochet fermant en tête : une classe POSIX ne connaît pas l'échappement.
motif='^[][0-9a-fA-F.:]+:([0-9]+)$'
[[ "$ecoute" =~ $motif ]] || erreur "--ecoute attendu : adresse:port"
port="${BASH_REMATCH[1]}"
for valeur in "$annuaire" "$autorite"; do
  [[ "$valeur" =~ ^[A-Za-z0-9/:._-]*$ ]] || erreur "valeur inattendue : $valeur"
done
[ "$(uname -m)" = x86_64 ] || erreur "processeur $(uname -m) : seul x86_64 est pris en charge"

# Port libre, ou déjà tenu par ce relais (mise à jour).
if ! systemctl is-active --quiet $NOM && command -v ss > /dev/null; then
  occupant="$(ss -Hltnp "sport = :$port" | sed -n 's/.*users:(("\([^"]*\)".*/\1/p' | head -n 1)"
  [ -z "$occupant" ] || erreur "le port $port est déjà utilisé par $occupant : arrêtez-le, ou choisissez un autre serveur"
fi
ok "Port $port libre"

travail="$(mktemp -d)"
trap 'rm -rf "$travail"' EXIT
if [ -n "$fichier" ]; then
  cp "$fichier" "$travail/$NOM"
  cp "${unite:?--unite attendu avec --programme}" "$travail/$NOM.service"
  for f in mettre-a-jour.sh $NOM-maj.service $NOM-maj.timer; do cp "$(dirname "$unite")/$f" "$travail/"; done
else
  [[ "$URL_PROGRAMME" == https://* && "$SHA256" =~ ^[0-9a-f]{64}$ ]] \
    || erreur "cet installeur n'a pas été publié : adresse du programme absente"
  curl -fsSL --proto '=https' --retry 3 -o "$travail/relais.tar.gz" "$URL_PROGRAMME" \
    || erreur "téléchargement impossible : $URL_PROGRAMME"
  echo "$SHA256  $travail/relais.tar.gz" | sha256sum -c --status \
    || erreur "le fichier téléchargé n'est pas celui attendu : rien n'a été installé"
  tar -C "$travail" --no-same-owner -xzf "$travail/relais.tar.gz"
fi
chmod 0755 "$travail/$NOM"
version="$("$travail/$NOM" --version)" || erreur "le programme ne démarre pas sur ce serveur"

id -u $NOM > /dev/null 2>&1 \
  || useradd --system --home-dir "$DONNEES" --shell /usr/sbin/nologin $NOM
options="--domaine $domaine --proprietaire $proprietaire --ecoute $ecoute"
[ -z "$annuaire" ] || options="$options --annuaire $annuaire"
[ -z "$autorite" ] || options="$options --autorite $autorite"
printf 'OPTIONS=%s\n' "$options" > "$travail/env"
install -m 0644 "$travail/env" "$REGLAGES"
install -m 0644 "$travail/$NOM.service" "$UNITE"
install -m 0755 "$travail/$NOM" "$PROGRAMME.nouveau"
mv -f "$PROGRAMME.nouveau" "$PROGRAMME"
install -d -m 0755 "$OUTILS"
install -m 0755 "$travail/mettre-a-jour.sh" "$OUTILS/mettre-a-jour.sh.nouveau"
mv -f "$OUTILS/mettre-a-jour.sh.nouveau" "$OUTILS/mettre-a-jour.sh"
install -m 0644 "$travail/$NOM-maj.service" "$MAJ.service"
install -m 0644 "$travail/$NOM-maj.timer" "$MAJ.timer"
ok "Relais installé ($version)"

parefeu=''
! command -v ufw > /dev/null || parefeu="$(LC_ALL=C ufw status 2>/dev/null || true)"
if grep -q '^Status: active' <<< "$parefeu"; then
  ufw allow "$port/tcp" > /dev/null && ok "Pare-feu du serveur (ufw) : port $port ouvert"
fi

resoudre() { getent ahosts "$1" | awk '{print $1}' | sort -u | paste -sd ' ' || true; }
# Entrée exacte à créer chez le fournisseur de domaine.
entree_dns() {
  attention "À faire dans la zone DNS de votre domaine, chez celui qui la gère :"
  attention "  type A, nom « $domaine », cible ${publique:-« adresse IP publique de ce serveur, donnée par votre hébergeur »}"
}

# Le nom doit mener ici ; sinon le certificat attendra. L'adresse publique est lue sur ce
# serveur, sans rien demander à un service extérieur ; inconnue s'il est derrière un routeur.
ici='' publique='' ailleurs=non
if command -v ip > /dev/null; then
  ici="$(ip -o addr show | awk '{sub("/.*", "", $4); print $4}')"
  publique="$(ip -4 route get 1.1.1.1 2> /dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1 || true)"
  privees='^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)'
  [[ ! "$publique" =~ $privees ]] || publique=''
fi
adresses="$(resoudre "$domaine")"
if [ -z "$adresses" ]; then
  ailleurs=oui
  attention "$domaine n'existe pas encore"
  entree_dns
elif [ -n "$ici" ] && grep -qxF "${adresses// /$'\n'}" <<< "$ici"; then
  ok "$domaine mène à ce serveur"
elif [ -z "$publique" ]; then
  attention "$domaine mène à $adresses : vérifiez que c'est bien l'adresse publique de ce serveur"
else
  ailleurs=oui
  attention "$domaine mène à un autre serveur ($adresses), pas à celui-ci ($publique)"
  if [ "$(resoudre "essai-$RANDOM$RANDOM.${domaine#*.}")" = "$adresses" ]; then
    attention "Tous les noms de ${domaine#*.} y mènent (entrée « * ») : gardez-la, une entrée propre à ce nom passe avant"
  fi
  entree_dns
  attention "Avec Cloudflare : nuage gris (« DNS seulement »). Le relais ne passe pas par un autre serveur web"
fi

systemctl daemon-reload
systemctl enable $NOM > /dev/null 2>&1
systemctl restart $NOM
case "$maj" in
  oui) systemctl enable --now $NOM-maj.timer > /dev/null 2>&1; ok "Mise à jour automatique activée, chaque nuit" ;;
  non) systemctl disable --now $NOM-maj.timer > /dev/null 2>&1 || true; ok "Mise à jour automatique arrêtée" ;;
esac
verif=(curl -fsS -o /dev/null --max-time 5 --noproxy '*' --resolve "$domaine:$port:127.0.0.1")
[ -z "$autorite" ] || verif+=(--insecure)
# Nom absent ou menant ailleurs : le certificat ne viendra pas, inutile d'attendre longtemps.
essais=45
[ "$ailleurs" = non ] || essais=4
for _ in $(seq "$essais"); do
  if "${verif[@]}" "https://$domaine:$port/ping" 2> /dev/null; then
    ok "Certificat HTTPS obtenu, relais démarré ; il redémarrera avec le serveur"
    printf '\nTerminé. Retournez dans RustRouter et cliquez sur « Vérifier ».\n'
    exit 0
  fi
  systemctl is-active --quiet $NOM || erreur "le relais s'est arrêté : journalctl -u $NOM -n 30"
  sleep 2
done
attention "Relais installé, mais sans certificat HTTPS pour l'instant."
if [ "$ailleurs" = oui ]; then
  attention "Une fois l'entrée DNS ajoutée (quelques minutes, parfois une heure), collez de nouveau la même ligne ici"
else
  attention "Vérifiez que le port $port en TCP est ouvert, aussi chez votre hébergeur, puis collez de nouveau la même ligne ici"
  attention "Détail : journalctl -u $NOM -n 30"
fi
exit 1
}

principal "$@"
