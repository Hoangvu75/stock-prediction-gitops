#!/usr/bin/env bash
# Creates the container `ollama`, which runs the language model of the pipeline `explain`, and pulls its models.
# Safe to run again: it starts a container that is stopped, pulls only what is missing and never deletes anything.
#
# It runs next to the cluster and not in it, because the node of kind cannot use the GPU.
# To change a setting, first remove the container by hand. The models stay, in the volume `ollama`.
set -euo pipefail

for tool in docker curl; do
  command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done

name=ollama
url=http://127.0.0.1:11434
image=ollama/ollama:0.40.26@sha256:668c3d617fb5909328accbb74eb435e2fde5573a6b8227636c6d90fa0abf52b5

settings=(
  --gpus all
  # Back after a reboot, but not after somebody stopped it on purpose
  --restart unless-stopped
  # The model is in the memory of the GPU. Without a limit, a leak here would take the memory of the cluster.
  # The same number twice means no swap
  --memory 4g --memory-swap 4g
  # The models outlive the container
  -v ollama:/root/.ollama
  # Ollama has no login, so only this machine can reach it
  -p 127.0.0.1:11434:11434
  # Here the pods find it, as ollama.kind
  --network kind
  # Room for a question together with its articles
  -e OLLAMA_CONTEXT_LENGTH=8192
  # One question after the other: two at once would need twice this room on the GPU
  -e OLLAMA_NUM_PARALLEL=1
  # Frees the GPU soon after the last question
  -e OLLAMA_KEEP_ALIVE=2m
  # Otherwise it keeps old prompts in memory until it is killed
  -e LLAMA_ARG_CACHE_RAM=0
  -e LLAMA_ARG_CTX_CHECKPOINTS=0
)

case "$(docker container inspect --format '{{.State.Running}}' "$name" 2>/dev/null || true)" in
  true) echo "runs already" ;;
  false)
    docker start "$name" >/dev/null
    echo "started: it was stopped"
    ;;
  *)
    docker run --detach --name "$name" "${settings[@]}" "$image" >/dev/null
    echo "created"
    ;;
esac

tags() { curl -fsS --max-time 10 "$url/api/tags"; }
for _ in {1..30}; do
  tags >/dev/null 2>&1 && break
  sleep 2
done
tags >/dev/null || { echo "Ollama does not answer: docker logs $name" >&2; exit 1; }

# Empty when the model is not there. In the answer, the digest follows the name, before the next brace
digest_of() { tags | sed -n "s/.*\"name\":\"$1\"[^{}]*\"digest\":\"\([0-9a-f]*\)\".*/\1/p"; }

# A name can point to other files tomorrow, and then the answers would change without a change in Git
pull() {
  local model=$1 expected=$2 actual
  actual=$(digest_of "$model")
  if [ -n "$actual" ]; then
    echo "there already: $model"
  else
    docker exec "$name" ollama pull "$model"
    actual=$(digest_of "$model")
  fi
  [ "$actual" = "$expected" ] || {
    echo "$model points to other files now: expected $expected, found ${actual:-nothing}." >&2
    echo "Try the new files first, then change the digest in bootstrap/ollama.sh." >&2
    exit 1
  }
}

pull gemma4:12b-it-qat 38044be4f923e5a55264ed7df4eaac2676651a905f735197c504045140c02bd3
pull bge-m3:latest 7907646426070047a77226ac3e684fbbe8410524f7b4a74d02837e43f2146bab
