#!/usr/bin/env bash
# Prepara un EC2 Ubuntu (22.04/24.04) para el backend de AndesStay.
# Se puede pegar como "User data" al crear la instancia o ejecutar con: sudo bash bootstrap-ec2.sh
# Instala Docker + Compose y clona los cuatro repositorios en /home/ubuntu/AndesStay.
# No crea el archivo .env: se copia aparte (nunca va en el repositorio ni en el user data).
set -euo pipefail

apt-get update -y
apt-get install -y ca-certificates curl git
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
. /etc/os-release
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
usermod -aG docker ubuntu
systemctl enable --now docker

# Swap de 2 GB: la compilación Maven de cuatro imágenes en un t3.medium puede quedarse sin memoria.
if [ ! -f /swapfile ]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

sudo -u ubuntu mkdir -p /home/ubuntu/AndesStay
cd /home/ubuntu/AndesStay
for repo in ms-andesstay-bff ms-andesstay-reservations ms-andesstay-catalog ms-andesstay-kafka-admin; do
  [ -d "$repo" ] || sudo -u ubuntu git clone "https://github.com/Alexdevnanobytes/${repo}.git"
done
echo "Listo. Falta copiar ms-andesstay-bff/deploy/.env y ejecutar: docker compose up -d --build"
