---
name: autoreason
description: Iteratively refine subjective work (writing, arguments, legal drafts, marketing copy) through adversarial multi-agent debate with blind judging. Extension of Karpathy's autoresearch pattern to domains without numeric metrics. Use when optimizing persuasion, clarity, tone, or quality of any text output. Triggers on "autoreason", "debate loop", "refine this draft", "adversarial editing", "make this more convincing", "iterative refinement". Do NOT use for tasks with objective metrics (use autoresearch instead). Do NOT use for simple one-shot edits.
---

# Autoreason — Adversarial Refinement for Subjective Work

Iteratively improve text through isolated agent debate. Each role gets fresh context (no shared state = no groupthink). Loop until convergence.

Based on SHL0MS's autoreason method, extended from Karpathy's autoresearch.

## Core Loop

```
Round N:
  1. STRAWMAN  — attacks version A (critique only, no fixes)
  2. REWRITER  — sees task + A + critique → produces version B
  3. SYNTHESIZER — sees task + A + B → merges best of both → version AB
  4. JUDGES (3x) — blind panel, randomized labels, ranked choice
  5. Winner becomes new A → repeat
  
  Convergence: A wins 2 rounds in a row → stop
```

## Critical Design Principle

**Every agent gets fresh context.** No agent sees prior rounds, other agents' reasoning, or accumulated history. This prevents:
- Sycophantic drift (agents start agreeing)
- Style convergence (output shaped by prompt patterns, not quality)
- Confirmation bias (critic anticipates writer's style)

## Usage

### Quick Start
```bash
# From the skill directory:
cd skills/autoreason

# Basic usage — refine a draft
./scripts/loop.sh --task "Write a LinkedIn post about why lawyers should learn to code" --rounds 5

# Refine an existing file
./scripts/loop.sh --task "Improve this legal memo" --input /path/to/memo.md --rounds 3

# Custom output directory
./scripts/loop.sh --task "..." --output /tmp/autoreason-run --rounds 4
```

### What You Get
```
output/
├── round-1/
│   ├── version-a.md          # Starting draft (or input file)
│   ├── strawman-critique.md  # Attack on A
│   ├── version-b.md          # Rewrite incorporating critique
│   ├── version-ab.md         # Synthesis of A + B
│   ├── judge-1.md            # Blind judge 1 ranking
│   ├── judge-2.md            # Blind judge 2 ranking
│   ├── judge-3.md            # Blind judge 3 ranking
│   └── result.md             # Winner + Borda scores
├── round-2/
│   └── ...
├── best.md                   # Final winning version
└── log.md                    # Full run log with timing
```

### Parameters
- `--task` (required): The task/brief for what you're creating or improving
- `--input`: Starting file (if refining existing work). Without this, round 1 generates from scratch.
- `--rounds`: Max rounds before forced stop (default: 5)
- `--output`: Output directory (default: `./output/{timestamp}`)
- `--model`: Claude model to use (default: uses claude CLI default)
- `--verbose`: Show agent outputs in real-time

### Requirements
- `claude` CLI installed and authenticated (Claude Code / Claude Max)
- bash 4+
- That's it. No frameworks, no dependencies.

## How It Works (Detail)

### Agent Roles — read `references/prompts.md` for full prompt templates

| Role | Sees | Produces | Key constraint |
|------|------|----------|----------------|
| **Author** | Task only | Draft A | Only runs round 1 if no --input |
| **Strawman** | Task + A | Critique | Must NOT suggest fixes — only identify problems |
| **Rewriter** | Task + A + critique | Draft B | Fresh perspective, informed by critique |
| **Synthesizer** | Task + A + B | Draft AB | Merge best elements, resolve conflicts |
| **Judge** (x3) | Task + 3 versions (randomized labels) | Ranked choice | Blind — doesn't know which is A/B/AB |

### Convergence
- After judging, winner becomes new version A
- If A (the incumbent) wins 2 consecutive rounds → converged, stop
- Forces stop at --rounds max even without convergence

### Blind Judging
- Versions presented as "Version 1", "Version 2", "Version 3"
- Label assignment randomized per judge
- Each judge ranks all 3 with reasoning
- Borda count: 1st=3pts, 2nd=2pts, 3rd=1pt
- Ties broken by: most 1st-place votes, then random

## Customization

### Custom Judging Criteria
Add a `--criteria` file with evaluation rubric:
```bash
./scripts/loop.sh --task "..." --criteria criteria.md
```

The criteria file should list what matters most for this particular task. Judges will use it as their evaluation framework. See `references/sample-criteria.md` for examples.

### Legal-Specific Use Cases
- Contract clause optimization (indemnification, limitation of liability)
- Legal memo persuasiveness
- Client communication clarity
- Brief argument structure
- Marketing copy for legal services

## Adapting for Other Agent Runners

The loop script uses `claude --print` by default. To adapt:
- Replace the `run_agent()` function in `scripts/loop.sh`
- Any CLI that takes a prompt on stdin and outputs to stdout works
- Each call MUST be stateless (fresh context per invocation)
