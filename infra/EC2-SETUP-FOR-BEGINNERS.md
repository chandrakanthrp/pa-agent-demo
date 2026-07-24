# EC2 setup, from zero

A complete walkthrough. Follow it top to bottom. Where a step matters more
than it looks, there's a **Why** note — read those, they're the places people
get stuck.

The whole thing takes about 90 minutes the first time, most of which is
waiting for downloads. Budget an evening, not a weekend.

The mental model: you'll rent one Linux computer in AWS, install Docker on it,
run the whole demo stack there, and reach it from your laptop through a secure
tunnel — **no open ports, no SSH keys, no passwords**. That tunnel is called
SSM, and it's both easier and safer than the old key-pair way.

---

## Part 0 — On your own laptop first (15 min)

You need two small tools locally: the AWS CLI, and the SSM plugin that lets it
tunnel.

### 0.1 Install the AWS CLI

**Mac:**
```bash
curl "https://awscli.amazonaws.com/AWSCLIV2.pkg" -o "AWSCLIV2.pkg"
sudo installer -pkg AWSCLIV2.pkg -target /
```

**Windows:** download and run
`https://awscli.amazonaws.com/AWSCLIV2.msi`

Verify:
```bash
aws --version      # expect aws-cli/2.x
```

### 0.2 Install the Session Manager plugin

This is separate from the CLI and easy to forget — without it, the tunnel
command fails with a confusing error.

**Mac (Apple Silicon):**
```bash
curl "https://s3.amazonaws.com/session-manager-downloads/plugin/latest/mac_arm64/session-manager-plugin.pkg" -o "sm.pkg"
sudo installer -pkg sm.pkg -target /
sudo ln -s /usr/local/sessionmanagerplugin/bin/session-manager-plugin /usr/local/bin/session-manager-plugin
```

**Mac (Intel):** same, but swap `mac_arm64` for `mac` in the URL.

**Windows (PowerShell as Administrator):**
```
https://s3.amazonaws.com/session-manager-downloads/plugin/latest/windows/SessionManagerPluginSetup.exe
```
Download and run it.

Verify:
```bash
session-manager-plugin      # should print "The Session Manager plugin is installed successfully"
```

### 0.3 Connect the CLI to your account

```bash
aws configure
```

It asks four things:
- **Access Key ID** and **Secret Access Key** — create these in the AWS
  Console under **IAM → Users → your user → Security credentials → Create
  access key → CLI**. Copy both immediately; the secret is shown once.
- **Default region** — pick one near you and *remember it*. `us-east-1`,
  `us-west-2`, `ca-central-1` (Canada, closest to you). Everything from here
  must use the same region.
- **Output format** — type `json`.

Test:
```bash
aws sts get-caller-identity     # prints your account number — you're connected
```

> **Why SSM instead of SSH?** The old way opens port 22 to the internet and
> hands you a `.pem` key file to guard. SSM opens *nothing* — your laptop and
> the instance meet through the AWS API, authenticated by the credentials you
> just configured. Fewer moving parts, and nothing exposed for a scanner to
> find. This matters here because the demo runs a FHIR server full of
> (synthetic) patient data, and an open FHIR server is a bad look even when
> the data is fake.

---

## Part 1 — Create the instance's permission role (10 min)

The instance needs permission to talk to SSM. In AWS, permissions attach to a
**role**, and the role attaches to the instance.

1. Console → search **IAM** → open it.
2. Left menu → **Roles** → **Create role**.
3. **Trusted entity type:** AWS service. **Use case:** EC2. Next.
4. Search and tick **`AmazonSSMManagedInstanceCore`**. Just that one. Next.
5. Name it `pa-demo-ssm-role`. **Create role**.

That's the entire IAM setup. One role, one policy.

> **Why:** without this role the instance won't appear in SSM and the tunnel
> can't find it. If you later run `tunnel.sh` and it says the target isn't
> connected, 90% of the time it's this — the role wasn't attached at launch.

---

## Part 2 — Launch the instance (15 min)

1. Console → **EC2** → **Instances** → **Launch instances**.

2. **Name:** `pa-agent-demo`.

3. **Application and OS Image:** search **Ubuntu**, pick **Ubuntu Server 22.04
   LTS**. Confirm the architecture says **64-bit (x86)**, *not* ARM.
   > **Why x86:** several containers in this stack are built for Intel only,
   > and Mule on ARM is a fight you don't want. The cheaper ARM instances are
   > a false economy here.

4. **Instance type:** `m6i.2xlarge`.
   > 8 vCPU, 32 GB. If it's not offered, `m5.2xlarge` is fine. Don't go below
   > 32 GB of RAM — the Da Vinci stack alone wants ~10 GB and the OOM killer
   > will start taking out containers if you crowd it.

5. **Key pair:** click **Proceed without a key pair (not needed)**.
   > **Why none:** you're connecting via SSM, so there's no key to manage.
   > This is the good path, even though AWS nudges you toward creating one.

6. **Network settings** → **Edit**:
   - **Firewall (security groups):** Create new.
   - **Delete any inbound rule it pre-fills**, including the default SSH rule.
     Leave inbound **empty**. Outbound stays as-is (allow all).
   > **Why empty inbound:** SSM needs no inbound ports. An empty inbound rule
   > set is the whole security story here — nothing can reach the box from the
   > internet, but it can still reach out to pull Docker images, and you can
   > still tunnel in.

7. **Configure storage:** change the root volume to **150 GB**, type **gp3**.
   > **Why 150:** the default 8 GB fills before Docker finishes pulling images.
   > Running out of disk halfway through is the single most common way this
   > setup fails.

8. **Advanced details** — two things here:
   - **IAM instance profile:** select `pa-demo-ssm-role` (from Part 1).
   - **User data:** scroll to the bottom, paste the entire contents of
     `infra/ec2-bootstrap.sh` into the box.
   > **Why user data:** this script runs once, automatically, the first time
   > the instance boots — it installs Docker, Java, Node, and everything else.
   > You paste it once and the machine sets itself up while you make coffee.

9. **Launch instance.**

10. Wait. The bootstrap takes about 8–10 minutes after the instance shows
    "Running". It's installing a lot. Don't rush to the next part.

> **The IAM-role-after-launch trap:** if you forgot the role in step 8, you
> can add it later — select the instance → **Actions → Security → Modify IAM
> role** — but you must then **reboot** for SSM to pick it up. Easier to get
> it right at launch.

---

## Part 3 — Get the code onto the instance (10 min)

First, connect a plain shell (no tunnel yet). Grab your instance ID from the
EC2 console — it looks like `i-0abc123def4567890`.

```bash
aws ssm start-session --target i-0abc123def4567890
```

If this drops you at a `$` prompt, everything so far worked. If it complains
the target isn't connected, wait two minutes (bootstrap may still be running)
and retry; if it persists, it's the IAM role from Part 1.

Now become the normal user and pull the code:

```bash
sudo su - ubuntu
cd ~/pa-agent-demo
```

You need the project files here. Two ways:

**If you pushed the repo to GitHub:**
```bash
git clone https://github.com/<you>/pa-agent-demo.git .
```

**If you just have the zip locally:** exit the session, and from your laptop
upload it through SSM (no scp needed):
```bash
# on your laptop
aws s3 cp pa-agent-demo.zip s3://<some-bucket-you-own>/
# back in the instance session
aws s3 cp s3://<some-bucket-you-own>/pa-agent-demo.zip .
unzip pa-agent-demo.zip
```
> No bucket? Create one: `aws s3 mb s3://pa-demo-<your-initials>-2026`.
> Bucket names are globally unique, so add something personal.

Confirm the bootstrap finished:
```bash
cat /var/log/pa-demo-bootstrap.done    # should print "bootstrap complete"
docker --version                        # should print a version
```

---

## Part 4 — Start the stack (15 min)

```bash
cd ~/pa-agent-demo
cp .env.example .env
nano .env         # fill in the two Langfuse random strings; save with Ctrl-O, Enter, Ctrl-X
```

For the Langfuse secrets, any 32-ish random characters work. Generate them:
```bash
openssl rand -hex 16      # run twice, paste one into each field
```

Bring it up:
```bash
docker compose up -d
```

The **first** run downloads and builds images — the Da Vinci RIs compile from
source, so expect 10–15 minutes. Watch the slowest one:
```bash
docker compose logs -f prior-auth
# wait for "Started PriorAuthApplication", then Ctrl-C to stop watching
```

The DTR app runs separately (it wants a browser-served UI):
```bash
cd ~/dtr 2>/dev/null || (cd ~ && git clone https://github.com/HL7-DaVinci/dtr.git && cd dtr)
npm install && npm start &
```

---

## Part 5 — Check it works (5 min)

Still inside the instance:
```bash
cd ~/pa-agent-demo
./scripts/smoke-test.sh infra
```

You want every line to say `[ok]`. If some fail, give it another two minutes
(services stagger their startup) and run it again. Common first-run misses:
`test-ehr` is slow to become healthy, and `prior-auth` needs the longest.

Then load patients:
```bash
./scripts/gen-patients.sh 60
python3 data/craft-cases.py --in synthea/out/fhir --out out/cases
./scripts/load-to-ehr.sh
```

---

## Part 6 — Reach it from your laptop (5 min)

Everything above ran *inside* the instance. To see the web UIs (Langfuse, the
FHIR endpoints, your Mule apps) in your laptop browser, open the tunnel.

**Exit** the instance session first (`exit` until you're back on your laptop),
then:

```bash
cd pa-agent-demo
./infra/tunnel.sh i-0abc123def4567890
```

Leave that terminal open — it holds the tunnels. In your browser:

- `http://localhost:8080/test-ehr/r4/metadata` — the EHR
- `http://localhost:9015/fhir/metadata` — the payer (PAS)
- `http://localhost:3100` — Langfuse
- `http://localhost:8161` — Artemis queue console

> **Why the tunnel makes localhost work:** the script forwards each port so
> your laptop's `localhost:8080` *is* the instance's `localhost:8080`. This is
> deliberate — the Da Vinci RIs bake `localhost` into the URLs they generate,
> so anything else breaks the chain. Keep believing you're local and it all
> lines up. (This is explained further at the top of `infra/tunnel.sh`.)

---

## Part 7 — The two habits that save you money and pain

**Stop the instance every night.** You pay per hour it runs (~$0.38), plus a
small flat charge for the disk. Stopping it drops you to just the disk (~$12/mo).

```bash
aws ec2 stop-instances --instance-ids i-0abc123def4567890
# next day:
aws ec2 start-instances --instance-ids i-0abc123def4567890
```
> Stopping keeps everything; it's a pause, not a delete. The instance ID stays
> the same, so tomorrow's tunnel command is identical.

**Snapshot once it's working.** The moment `smoke-test.sh infra` is fully
green and patients are loaded, make an image:

EC2 console → select the instance → **Actions → Image and templates → Create
image**. Name it `pa-demo-working`.
> **Why:** if a container ever wedges before a demo, you relaunch from this
> image and you're back in ~4 minutes instead of redoing this whole document.
> Rebuilding the Da Vinci stack from scratch is the painful part — this is
> your insurance against doing it at 8am on demo day.

---

## When you're completely done

If you want it all gone (no more charges at all):

EC2 → select instance → **Actions → Terminate**. Then delete any AMI/snapshots
you made (EC2 → AMIs, and EC2 → Snapshots) since those carry a small storage
cost.

Terminate is permanent. If you might demo again next month, **stop** instead
and just eat the ~$12/mo disk cost.

---

## When something's wrong — first three things to check

1. **Tunnel says target not connected** → the IAM role (Part 1). Confirm it's
   attached: EC2 → instance → Security tab → IAM Role should show
   `pa-demo-ssm-role`. If you added it late, reboot the instance.
2. **A service fails smoke-test** → `docker compose ps` shows what's up;
   `docker compose logs <name>` shows why. Usually it just needs another
   minute, or the box is low on RAM (`free -h` — if swap is heavily used,
   you undersized the instance).
3. **Disk full** (`df -h` shows 100%) → you launched with the default 8 GB
   instead of 150. Easiest fix is to terminate and relaunch with the storage
   set correctly.
