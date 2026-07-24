#!/usr/bin/env bash
# EC2 user-data for the prior-auth demo host.
#
#   Instance : m6i.2xlarge (8 vCPU / 32 GB) — or r6i.xlarge if you build
#              the Mule apps elsewhere. This stack is memory-bound, not
#              CPU-bound.
#   Storage  : gp3, 150 GB. Not 30. Java images + Presidio models + any
#              Ollama weights fill a small volume fast, and running out of
#              disk mid-build is a miserable way to lose an evening.
#   IAM role : AmazonSSMManagedInstanceCore  (that's it)
#   Security : NO inbound rules. None. Access is via SSM port forwarding.
#              An internet-reachable FHIR server full of Synthea patients is
#              legally fine and optically terrible.
#   AMI      : Ubuntu 22.04 LTS, x86_64. Stay off Graviton — several images
#              here are amd64-only and Mule on ARM64 is not a fight worth
#              having for a demo.
set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update && apt-get upgrade -y

apt-get install -y \
  ca-certificates curl gnupg git unzip jq \
  openjdk-17-jdk maven python3-pip redis-tools \
  build-essential

# ---- Docker ---------------------------------------------------------------
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
  | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io \
                   docker-buildx-plugin docker-compose-plugin
usermod -aG docker ubuntu
systemctl enable --now docker

# ---- Node (DTR RI) --------------------------------------------------------
curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
apt-get install -y nodejs

# ---- SSM agent (usually preinstalled on Ubuntu AMIs; make sure) -----------
snap install amazon-ssm-agent --classic || true
systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service || true

# ---- Kernel tuning --------------------------------------------------------
# Elasticsearch-style limits: HAPI and the Java RIs will thrash without these.
sysctl -w vm.max_map_count=262144
echo 'vm.max_map_count=262144' >> /etc/sysctl.conf
# Swap as a safety net. The stack peaks well above steady-state during the
# initial image builds; without swap the OOM killer takes out Postgres and
# you spend an hour wondering why Langfuse won't start.
fallocate -l 8G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab

# ---- Standalone Mule runtime ---------------------------------------------
# Studio stays on your laptop (or use Anypoint Code Builder in the browser).
# GUI-over-DCV is genuinely unpleasant. Build the jar wherever, scp it to
# apps/, and the runtime hot-deploys.
MULE_VERSION=4.9.0
cd /opt
curl -fsSLO "https://repository.mulesoft.org/nexus/content/repositories/releases/org/mule/distributions/mule-standalone/${MULE_VERSION}/mule-standalone-${MULE_VERSION}.tar.gz" || \
  echo "WARN: fetch mule-standalone manually — the EE distribution needs credentials"
[ -f "mule-standalone-${MULE_VERSION}.tar.gz" ] && {
  tar xzf "mule-standalone-${MULE_VERSION}.tar.gz"
  ln -s "/opt/mule-standalone-${MULE_VERSION}" /opt/mule
  chown -R ubuntu:ubuntu /opt/mule*
}

# ---- Repo -----------------------------------------------------------------
sudo -u ubuntu bash <<'USER'
cd /home/ubuntu
# git clone <your fork of pa-agent-demo> pa-agent-demo
mkdir -p pa-agent-demo && cd pa-agent-demo
pip3 install --user pyyaml
USER

cat > /etc/motd <<'MOTD'

  Prior-auth agent demo host
  --------------------------
  cd ~/pa-agent-demo
  cp .env.example .env      # then edit
  docker compose up -d
  ./scripts/smoke-test.sh infra

  Access from your laptop via SSM port forwarding — there are no open ports:
     ./infra/tunnel.sh <instance-id>

  When smoke-test goes fully green:  CREATE AN AMI.
  Rebuilding the Da Vinci stack is the painful part, and you do not want to
  be doing it at 08:00 on demo day.

MOTD

echo "bootstrap complete" > /var/log/pa-demo-bootstrap.done
