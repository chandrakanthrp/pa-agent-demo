# Running this on EC2

## Shape

| | |
|---|---|
| Instance | `m6i.2xlarge` — 8 vCPU / 32 GB |
| Storage | gp3, **150 GB** |
| AMI | Ubuntu 22.04 LTS, **x86_64** |
| IAM role | `AmazonSSMManagedInstanceCore` |
| Security group | **no inbound rules** |

`r6i.xlarge` (4 vCPU / 32 GB) is cheaper and fine if you build the Mule apps
on your laptop — this stack is memory-bound, not CPU-bound. `t3.2xlarge` works
but CPU credits stall Java builds; `unlimited` mode erodes the saving.

Avoid Graviton. ~15% cheaper, and you will spend more than that in time.

## Cost

Roughly $0.38/hr running, plus ~$12/month for the volume **whether the
instance is on or off**.

At ~20 hours a week: **about $45/month.**

Stop it nightly. Forgetting once over a long weekend costs more than a week
of intended use, so put it on a schedule rather than relying on discipline:

```bash
aws events put-rule --name stop-pa-demo \
  --schedule-expression "cron(0 2 * * ? *)"
```

## Model inference

CPU inference on `m6i` is slow enough to kill a demo — a 45-second reasoning
step loses the room.

1. **Hosted API for the demo.** A few dollars of tokens covers the whole
   build and rehearsal. Keep Ollama installed so "we can run this entirely
   local" remains a true statement you can demonstrate on request.
2. `g5.xlarge` (~$1/hr) if you must show local inference live. Stop it
   religiously.
3. CPU Ollama with a small model — fine for smoke tests, not for the demo.

## Snapshot discipline

Two AMIs, taken in this order:

1. **After `smoke-test.sh infra` goes green** — the Da Vinci stack built and
   talking. This is the expensive-to-recreate state.
2. **After `load-to-ehr.sh` completes** — patients loaded, cohorts tagged.

From an AMI you are back up in about four minutes. From scratch it is most of
a day, and container wedges before a demo are not hypothetical.

## Before you launch anything

If this goes in a Cognizant or client AWS account, check first. Client-adjacent
tooling in a client account is a conversation with a compliance team, even
with entirely synthetic data. A personal account with SSM-only access and no
inbound rules is the clean path, and it keeps the demo yours.
