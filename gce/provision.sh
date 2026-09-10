#!/usr/bin/env bash
# Create the SFTP host on Google Compute Engine and configure it end to end.
#
#   gcloud auth login          # once, interactive, do this first
#   ./provision.sh             # everything else
#
# e2-micro in us-central1, us-west1 or us-east1 is inside Google's always free tier,
# so the VM itself costs nothing. A static external IP costs nothing while it is
# attached to a running instance, and the counterparty needs a stable host, so it is
# reserved rather than left ephemeral.
set -euo pipefail
cd "$(dirname "$0")"

PROJECT="${PROJECT:-}"
ZONE="${ZONE:-us-central1-a}"
REGION="${ZONE%-*}"
NAME="${NAME:-c3-sftp}"
: "${ADMIN_PW:?set ADMIN_PW}"
: "${BM101_PW:?set BM101_PW}"

if [ -z "$PROJECT" ]; then PROJECT=$(gcloud config get-value project 2>/dev/null); fi
[ -n "$PROJECT" ] && [ "$PROJECT" != "(unset)" ] || { echo "set PROJECT=... or gcloud config set project ..."; exit 1; }
echo "project $PROJECT  zone $ZONE  name $NAME"

gcloud services enable compute.googleapis.com --project "$PROJECT" -q

# Static IP first, so the instance is created holding it and the address never moves.
gcloud compute addresses describe "$NAME-ip" --region "$REGION" --project "$PROJECT" -q >/dev/null 2>&1 \
  || gcloud compute addresses create "$NAME-ip" --region "$REGION" --project "$PROJECT" -q
IP=$(gcloud compute addresses describe "$NAME-ip" --region "$REGION" --project "$PROJECT" --format='value(address)')
echo "static ip $IP"

gcloud compute firewall-rules describe "$NAME-allow-sftp" --project "$PROJECT" -q >/dev/null 2>&1 \
  || gcloud compute firewall-rules create "$NAME-allow-sftp" --project "$PROJECT" \
       --allow tcp:22 --target-tags "$NAME" --direction INGRESS \
       --description "SFTP for the census/results exchange" -q

gcloud compute instances describe "$NAME" --zone "$ZONE" --project "$PROJECT" -q >/dev/null 2>&1 \
  || gcloud compute instances create "$NAME" --project "$PROJECT" --zone "$ZONE" \
       --machine-type e2-micro --image-family debian-12 --image-project debian-cloud \
       --boot-disk-size 30GB --boot-disk-type pd-standard \
       --tags "$NAME" --address "$IP" -q

echo "waiting for ssh"
for i in $(seq 1 30); do
  gcloud compute ssh "$NAME" --zone "$ZONE" --project "$PROJECT" --command true -q >/dev/null 2>&1 && break
  sleep 10
done

gcloud compute scp setup_sftp.sh "$NAME":~/setup_sftp.sh --zone "$ZONE" --project "$PROJECT" -q
gcloud compute ssh "$NAME" --zone "$ZONE" --project "$PROJECT" -q --command \
  "sudo ADMIN_PW='$ADMIN_PW' BM101_PW='$BM101_PW' bash ~/setup_sftp.sh && rm -f ~/setup_sftp.sh"

echo
echo "SFTP host   $IP"
echo "  sftp admin@$IP"
echo "  sftp bm101@$IP"
echo
echo "Now verify:  HOST=$IP ADMIN_PW=... BM101_PW=... ./test_sftp.sh"
