#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# Autoreason — Adversarial Refinement Loop
# Iteratively improves text through isolated agent debate with blind judging.
# Requires: claude CLI (Claude Code / Claude Max)
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(dirname "$SCRIPT_DIR")"
PROMPTS_FILE="$SKILL_DIR/references/prompts.md"

# Defaults
TASK=""
INPUT_FILE=""
MAX_ROUNDS=5
OUTPUT_DIR=""
MODEL_FLAG=""
VERBOSE=false
CRITERIA_FILE=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Options:
  --task TEXT        Task/brief for what you're creating (required)
  --input FILE      Starting file to refine (optional; generates from scratch if omitted)
  --rounds N        Max rounds (default: 5)
  --output DIR      Output directory (default: ./output/TIMESTAMP)
  --model MODEL     Claude model override (default: CLI default)
  --criteria FILE   Evaluation criteria file for judges
  --verbose         Show agent outputs in real-time
  -h, --help        Show this help

Examples:
  $(basename "$0") --task "Write a LinkedIn post about why lawyers should learn to code"
  $(basename "$0") --task "Improve this memo" --input memo.md --rounds 3
  $(basename "$0") --task "Optimize this indemnification clause" --input clause.md --criteria legal-criteria.md
EOF
  exit 0
}

# Parse args
while [[ $# -gt 0 ]]; do
  case $1 in
    --task) TASK="$2"; shift 2 ;;
    --input) INPUT_FILE="$2"; shift 2 ;;
    --rounds) MAX_ROUNDS="$2"; shift 2 ;;
    --output) OUTPUT_DIR="$2"; shift 2 ;;
    --model) MODEL_FLAG="--model $2"; shift 2 ;;
    --criteria) CRITERIA_FILE="$2"; shift 2 ;;
    --verbose) VERBOSE=true; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1"; usage ;;
  esac
done

if [[ -z "$TASK" ]]; then
  echo "Error: --task is required"
  usage
fi

# Setup output directory
if [[ -z "$OUTPUT_DIR" ]]; then
  OUTPUT_DIR="./output/$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "$OUTPUT_DIR"

# Load criteria block if provided
CRITERIA_BLOCK=""
if [[ -n "$CRITERIA_FILE" && -f "$CRITERIA_FILE" ]]; then
  CRITERIA_BLOCK="EVALUATION CRITERIA:
$(cat "$CRITERIA_FILE")"
fi

# ============================================================================
# Agent runner — each call is stateless (fresh context)
# ============================================================================
run_agent() {
  local prompt="$1"
  local output_file="$2"
  local label="$3"

  if $VERBOSE; then
    echo "  → Running $label..."
  fi

  # Use claude CLI in print mode (non-interactive, no permissions needed)
  echo "$prompt" | claude --print $MODEL_FLAG > "$output_file" 2>/dev/null

  if [[ ! -s "$output_file" ]]; then
    echo "Error: $label produced empty output"
    exit 1
  fi

  if $VERBOSE; then
    echo "  ✓ $label done ($(wc -w < "$output_file") words)"
  fi
}

# ============================================================================
# Extract prompt template from prompts.md
# ============================================================================
get_prompt() {
  local role="$1"
  # Extract the code block after the role header
  awk "/^## ${role}/,/^---$/" "$PROMPTS_FILE" | sed -n '/^```$/,/^```$/p' | sed '1d;$d'
}

# ============================================================================
# Substitute variables in prompt
# ============================================================================
fill_prompt() {
  local template="$1"
  shift
  local result="$template"
  while [[ $# -gt 0 ]]; do
    local key="$1"
    local val="$2"
    result="${result//\{\{$key\}\}/$val}"
    shift 2
  done
  # Fill criteria block
  result="${result//\{\{CRITERIA_BLOCK\}\}/$CRITERIA_BLOCK}"
  echo "$result"
}

# ============================================================================
# Shuffle versions for blind judging — returns mapping
# ============================================================================
shuffle_versions() {
  # Generate random permutation of 1 2 3
  echo "$(shuf -e 1 2 3 | tr '\n' ' ')"
}

# ============================================================================
# Parse judge ranking output → extract version numbers
# ============================================================================
parse_ranking() {
  local judge_file="$1"
  # Extract lines like "1st: Version 2" → "2"
  grep -oP '1st:\s*Version\s*\K[0-9]+' "$judge_file" 2>/dev/null || echo "0"
}

# ============================================================================
# Borda count from 3 judges
# ============================================================================
borda_count() {
  local round_dir="$1"
  local -A scores=( [a]=0 [b]=0 [ab]=0 )
  local -A first_place=( [a]=0 [b]=0 [ab]=0 )

  for j in 1 2 3; do
    local judge_file="$round_dir/judge-${j}.md"
    local mapping_file="$round_dir/judge-${j}-mapping.txt"

    if [[ ! -f "$judge_file" || ! -f "$mapping_file" ]]; then
      continue
    fi

    # Read the label mapping (e.g., "1=ab 2=a 3=b")
    local -A label_map
    while IFS='=' read -r num ver; do
      label_map[$num]="$ver"
    done < "$mapping_file"

    # Parse rankings from judge output
    local rank1 rank2 rank3
    rank1=$(grep -oP '1st:\s*Version\s*\K[0-9]+' "$judge_file" 2>/dev/null | head -1)
    rank2=$(grep -oP '2nd:\s*Version\s*\K[0-9]+' "$judge_file" 2>/dev/null | head -1)
    rank3=$(grep -oP '3rd:\s*Version\s*\K[0-9]+' "$judge_file" 2>/dev/null | head -1)

    # Map back to real versions and add Borda points
    if [[ -n "$rank1" && -n "${label_map[$rank1]:-}" ]]; then
      local ver="${label_map[$rank1]}"
      scores[$ver]=$(( ${scores[$ver]} + 3 ))
      first_place[$ver]=$(( ${first_place[$ver]} + 1 ))
    fi
    if [[ -n "$rank2" && -n "${label_map[$rank2]:-}" ]]; then
      local ver="${label_map[$rank2]}"
      scores[$ver]=$(( ${scores[$ver]} + 2 ))
    fi
    if [[ -n "$rank3" && -n "${label_map[$rank3]:-}" ]]; then
      local ver="${label_map[$rank3]}"
      scores[$ver]=$(( ${scores[$ver]} + 1 ))
    fi
  done

  # Find winner
  local winner="a"
  local best_score=0
  local best_firsts=0
  for ver in a b ab; do
    local s=${scores[$ver]}
    local f=${first_place[$ver]}
    if (( s > best_score )) || (( s == best_score && f > best_firsts )); then
      winner="$ver"
      best_score=$s
      best_firsts=$f
    fi
  done

  echo "$winner"

  # Write detailed result
  cat > "$round_dir/result.md" <<RESULT
# Round Result

## Borda Scores
- Version A: ${scores[a]} points (${first_place[a]} first-place)
- Version B: ${scores[b]} points (${first_place[b]} first-place)
- Version AB: ${scores[ab]} points (${first_place[ab]} first-place)

## Winner: Version $(echo "$winner" | tr '[:lower:]' '[:upper:]')
RESULT
}

# ============================================================================
# MAIN LOOP
# ============================================================================

echo "╔══════════════════════════════════════════════════╗"
echo "║           AUTOREASON — Adversarial Loop          ║"
echo "╠══════════════════════════════════════════════════╣"
echo "║ Task: $(echo "$TASK" | head -c 42)..."
echo "║ Max rounds: $MAX_ROUNDS"
echo "║ Output: $OUTPUT_DIR"
echo "╚══════════════════════════════════════════════════╝"
echo ""

START_TIME=$(date +%s)

# Initialize log
cat > "$OUTPUT_DIR/log.md" <<LOG
# Autoreason Run Log
- **Task:** $TASK
- **Started:** $(date -Iseconds)
- **Max rounds:** $MAX_ROUNDS
- **Model:** ${MODEL_FLAG:-default}
LOG

# Round 1: Generate or use input as version A
ROUND_DIR="$OUTPUT_DIR/round-1"
mkdir -p "$ROUND_DIR"

if [[ -n "$INPUT_FILE" && -f "$INPUT_FILE" ]]; then
  echo "📄 Using input file as starting version A"
  cp "$INPUT_FILE" "$ROUND_DIR/version-a.md"
else
  echo "✍️  Round 1: Generating initial draft..."
  author_prompt="You are a skilled writer. Your job is to produce the best possible first draft for this task.

TASK:
$TASK

Write your response directly. No meta-commentary, no \"here's my draft\" preamble. Just the content."
  run_agent "$author_prompt" "$ROUND_DIR/version-a.md" "Author"
fi

# Track consecutive A wins for convergence
A_WIN_STREAK=0
CURRENT_A="$ROUND_DIR/version-a.md"

for round in $(seq 1 "$MAX_ROUNDS"); do
  ROUND_DIR="$OUTPUT_DIR/round-$round"
  mkdir -p "$ROUND_DIR"

  # Copy current A into this round if not already there
  if [[ ! -f "$ROUND_DIR/version-a.md" ]]; then
    cp "$CURRENT_A" "$ROUND_DIR/version-a.md"
  fi

  VERSION_A=$(cat "$ROUND_DIR/version-a.md")

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  ROUND $round / $MAX_ROUNDS"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  # --- STRAWMAN ---
  echo "🗡️  Strawman attacking version A..."
  strawman_prompt="You are an adversarial critic. Your ONLY job is to find weaknesses, flaws, and problems in this draft.

TASK (what the draft is trying to accomplish):
$TASK

DRAFT TO CRITIQUE:
$VERSION_A

RULES:
- DO NOT suggest fixes or improvements. Only identify problems.
- Be specific. Quote the exact text that's weak and explain WHY it's weak.
- Consider: clarity, persuasiveness, structure, tone, accuracy, missing elements, logical gaps, audience fit.
- Be ruthless but fair. Don't nitpick formatting — focus on substance.

$CRITERIA_BLOCK

Write your critique directly. No preamble."
  run_agent "$strawman_prompt" "$ROUND_DIR/strawman-critique.md" "Strawman"

  CRITIQUE=$(cat "$ROUND_DIR/strawman-critique.md")

  # --- REWRITER ---
  echo "📝 Rewriter producing version B..."
  rewriter_prompt="You are a skilled writer given a fresh opportunity to write for this task. You have access to the original draft and a critique of it.

TASK:
$TASK

ORIGINAL DRAFT:
$VERSION_A

CRITIQUE OF THE ORIGINAL:
$CRITIQUE

Your job: Write a NEW version that addresses the legitimate criticisms while preserving what works. You don't have to agree with every critique — use your judgment about what actually improves the piece.

Write your response directly. No meta-commentary about what you changed. Just the content."
  run_agent "$rewriter_prompt" "$ROUND_DIR/version-b.md" "Rewriter"

  VERSION_B=$(cat "$ROUND_DIR/version-b.md")

  # --- SYNTHESIZER ---
  echo "🔀 Synthesizer merging A + B..."
  synth_prompt="You are an expert editor. You have two versions of the same piece, written independently for the same task.

TASK:
$TASK

VERSION ALPHA:
$VERSION_A

VERSION BETA:
$VERSION_B

Your job: Create the best possible version by combining the strongest elements of both. This is NOT about compromise — it's about finding the version that best accomplishes the task, borrowing freely from either source.

You may restructure, rewrite, or blend as needed. The output should read as a polished, unified piece — not a patchwork.

Write your response directly. No meta-commentary. Just the content."
  run_agent "$synth_prompt" "$ROUND_DIR/version-ab.md" "Synthesizer"

  VERSION_AB=$(cat "$ROUND_DIR/version-ab.md")

  # --- JUDGES (3x, blind, randomized labels) ---
  echo "⚖️  Blind judge panel evaluating..."
  for j in 1 2 3; do
    # Randomize version order for this judge
    order=($(shuf -e a b ab))
    v1="${order[0]}"
    v2="${order[1]}"
    v3="${order[2]}"

    # Save mapping for Borda count
    echo "1=$v1" > "$ROUND_DIR/judge-${j}-mapping.txt"
    echo "2=$v2" >> "$ROUND_DIR/judge-${j}-mapping.txt"
    echo "3=$v3" >> "$ROUND_DIR/judge-${j}-mapping.txt"

    # Get content for each shuffled position
    get_version() {
      case "$1" in
        a) echo "$VERSION_A" ;;
        b) echo "$VERSION_B" ;;
        ab) echo "$VERSION_AB" ;;
      esac
    }

    SV1=$(get_version "$v1")
    SV2=$(get_version "$v2")
    SV3=$(get_version "$v3")

    judge_prompt="You are a blind judge evaluating three versions of the same piece. You do not know which version came first, which was revised, or how they were created. Evaluate purely on quality.

TASK (what these versions are trying to accomplish):
$TASK

$CRITERIA_BLOCK

VERSION 1:
$SV1

---

VERSION 2:
$SV2

---

VERSION 3:
$SV3

INSTRUCTIONS:
1. Read all three carefully.
2. Rank them 1st, 2nd, 3rd.
3. For each, write 1-2 sentences explaining your ranking.
4. Output your ranking in this EXACT format:

RANKING:
1st: Version [N] — [brief reason]
2nd: Version [N] — [brief reason]
3rd: Version [N] — [brief reason]"

    run_agent "$judge_prompt" "$ROUND_DIR/judge-${j}.md" "Judge $j"
  done

  # --- TALLY ---
  echo "📊 Tallying votes..."
  WINNER=$(borda_count "$ROUND_DIR")

  echo "  🏆 Round $round winner: Version $(echo "$WINNER" | tr '[:lower:]' '[:upper:]')"

  # Track convergence
  if [[ "$WINNER" == "a" ]]; then
    A_WIN_STREAK=$((A_WIN_STREAK + 1))
    echo "  📈 Incumbent A win streak: $A_WIN_STREAK"
  else
    A_WIN_STREAK=0
    # Winner becomes new A
    cp "$ROUND_DIR/version-${WINNER}.md" "$ROUND_DIR/new-a.md"
    CURRENT_A="$ROUND_DIR/version-${WINNER}.md"
  fi

  # Log round
  echo "" >> "$OUTPUT_DIR/log.md"
  echo "## Round $round" >> "$OUTPUT_DIR/log.md"
  echo "- Winner: Version $(echo "$WINNER" | tr '[:lower:]' '[:upper:]')" >> "$OUTPUT_DIR/log.md"
  echo "- A win streak: $A_WIN_STREAK" >> "$OUTPUT_DIR/log.md"
  cat "$ROUND_DIR/result.md" >> "$OUTPUT_DIR/log.md"

  # Check convergence
  if [[ $A_WIN_STREAK -ge 2 ]]; then
    echo ""
    echo "✅ CONVERGED — Version A won $A_WIN_STREAK consecutive rounds."
    echo "   No challenger could beat the incumbent. Stopping."
    break
  fi
done

# Copy best version to top level
cp "$CURRENT_A" "$OUTPUT_DIR/best.md"

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))

echo ""
echo "╔══════════════════════════════════════════════════╗"
echo "║                    COMPLETE                      ║"
echo "╠══════════════════════════════════════════════════╣"
echo "║ Best version: $OUTPUT_DIR/best.md"
echo "║ Rounds run: $round"
echo "║ Time: ${ELAPSED}s"
echo "╚══════════════════════════════════════════════════╝"

# Finalize log
echo "" >> "$OUTPUT_DIR/log.md"
echo "## Summary" >> "$OUTPUT_DIR/log.md"
echo "- **Rounds:** $round" >> "$OUTPUT_DIR/log.md"
echo "- **Converged:** $([ $A_WIN_STREAK -ge 2 ] && echo 'Yes' || echo 'No (hit max rounds)')" >> "$OUTPUT_DIR/log.md"
echo "- **Duration:** ${ELAPSED}s" >> "$OUTPUT_DIR/log.md"
echo "- **Finished:** $(date -Iseconds)" >> "$OUTPUT_DIR/log.md"
