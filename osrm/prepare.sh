#!/usr/bin/env bash
# Förbereder OSRM-data för Göteborg. Körs en gång, och igen när du vill ha färskare kartdata.
#
# Krav: docker och osmium-tool (Debian/Ubuntu: apt install osmium-tool)
#
#   ./prepare.sh                       # gångprofil, Göteborg
#   PROFILE=bicycle ./prepare.sh       # cykel
#   BBOX=11.90,57.68,12.02,57.73 ./prepare.sh   # mindre område
set -euo pipefail
cd "$(dirname "$0")"

PROFILE="${PROFILE:-foot}"                  # foot | bicycle | car
BBOX="${BBOX:-11.70,57.55,12.20,57.85}"     # minLon,minLat,maxLon,maxLat
IMAGE="${IMAGE:-ghcr.io/project-osrm/osrm-backend}"
NAME=goteborg

command -v osmium >/dev/null || { echo "osmium saknas: apt install osmium-tool"; exit 1; }
mkdir -p data
cd data

if [ ! -f sweden-latest.osm.pbf ] || [ "${REFRESH:-0}" = "1" ]; then
  echo ">> Hämtar Sverige från Geofabrik"
  curl -fL -o sweden-latest.osm.pbf https://download.geofabrik.de/europe/sweden-latest.osm.pbf
fi

echo ">> Klipper ut området ($BBOX) så att det räcker med lite RAM"
osmium extract -b "$BBOX" sweden-latest.osm.pbf -o "$NAME.osm.pbf" --overwrite

echo ">> Bygger routing-data med profil $PROFILE (MLD)"
docker run --rm -t -v "$PWD:/data" "$IMAGE" osrm-extract -p "/opt/$PROFILE.lua" "/data/$NAME.osm.pbf"
docker run --rm -t -v "$PWD:/data" "$IMAGE" osrm-partition "/data/$NAME.osrm"
docker run --rm -t -v "$PWD:/data" "$IMAGE" osrm-customize "/data/$NAME.osrm"

echo
echo "Klart. Starta servern med:  docker compose up -d"
echo "Testa:  curl 'http://localhost:5000/route/v1/$PROFILE/11.9686,57.7070;11.9796,57.6969?overview=false'"
echo "Kom ihåg att sätta OSRM_PROFILE=$PROFILE i backendens .env"
