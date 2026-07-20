#!/usr/bin/env bash
# ============================================================
# MonsterHunterSlice — repository setup
#
# Safe to run more than once. Every step checks whether it has
# already been done and skips rather than failing.
#
# RUN FROM THE PROJECT ROOT (the folder containing .uproject),
# WITH THE UNREAL EDITOR CLOSED.
# ============================================================

# Deliberately NOT using `set -e`. Several git commands return
# non-zero for benign "already done" conditions, and aborting on
# those is exactly what broke the previous version of this script.
set -uo pipefail

RED=$'\033[0;31m'; YEL=$'\033[0;33m'; GRN=$'\033[0;32m'; NC=$'\033[0m'

info() { echo "  $*"; }
ok()   { echo "${GRN}  ok${NC}    $*"; }
warn() { echo "${YEL}  warn${NC}  $*"; }
fail() { echo "${RED}  error${NC} $*"; exit 1; }
step() { echo; echo "==> $*"; }

# ------------------------------------------------------------
step "Checking we are in an Unreal project root"
# ------------------------------------------------------------
UPROJECT=$(ls -1 ./*.uproject 2>/dev/null | head -n1)
[ -n "$UPROJECT" ] || fail "No .uproject here. cd to the project root and re-run."

PROJECT_NAME=$(basename "$UPROJECT" .uproject)
ok "found $PROJECT_NAME.uproject"

# ------------------------------------------------------------
step "Checking the editor is closed"
# ------------------------------------------------------------
if ls Saved/*.lock >/dev/null 2>&1 || pgrep -f "UnrealEditor" >/dev/null 2>&1; then
    warn "Unreal may still be running. It writes to Saved/ and Intermediate/"
    warn "constantly, which pollutes the first commit."
    read -r -p "  Continue anyway? [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]] || exit 1
else
    ok "no editor detected"
fi

# ------------------------------------------------------------
step "Checking this is a Blank project, not a template"
# ------------------------------------------------------------
TEMPLATE_HITS=0
[ -d "Content/__ExternalActors__" ] && { warn "found Content/__ExternalActors__ (World Partition maps)"; TEMPLATE_HITS=1; }
ls -d Content/Variant_* >/dev/null 2>&1 && { warn "found Content/Variant_* (template variants)"; TEMPLATE_HITS=1; }
[ -d "Content/ThirdPerson" ] && { warn "found Content/ThirdPerson"; TEMPLATE_HITS=1; }

if [ "$TEMPLATE_HITS" -eq 1 ]; then
    warn "This looks like a template, not Blank. Committing it pulls"
    warn "hundreds of out-of-scope files into permanent history."
    read -r -p "  Continue anyway? [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]] || exit 1
else
    ok "no template content detected"
fi

# ------------------------------------------------------------
step "Verifying Git LFS"
# ------------------------------------------------------------
command -v git-lfs >/dev/null 2>&1 || fail \
"git-lfs not installed.
    Windows: winget install GitHub.GitLFS
    macOS:   brew install git-lfs
    Linux:   sudo apt install git-lfs
  Then reopen your shell and re-run."
ok "git-lfs present"

# ------------------------------------------------------------
step "Verifying git identity"
# ------------------------------------------------------------
if [ -z "$(git config user.email 2>/dev/null)" ] || [ -z "$(git config user.name 2>/dev/null)" ]; then
    fail "git identity not set. Run:
    git config --global user.name  \"Your Name\"
    git config --global user.email \"you@example.com\""
fi
ok "$(git config user.name) <$(git config user.email)>"

# ------------------------------------------------------------
step "Initializing repository"
# ------------------------------------------------------------
if [ -d .git ]; then
    ok "repo already exists, leaving it alone"
else
    git init -q && ok "git init"
fi
git branch -M main 2>/dev/null
git lfs install --local >/dev/null 2>&1 && ok "LFS hooks installed"

# ------------------------------------------------------------
step "Checking .gitignore and .gitattributes"
# ------------------------------------------------------------
[ -f .gitignore ]     || fail ".gitignore missing. Copy it here first."
[ -f .gitattributes ] || fail ".gitattributes missing. Copy it here first."
ok "both present"

# UE 5.6 + VS 17.14 emit the new XML solution format.
if ! grep -qx '\*\.slnx' .gitignore 2>/dev/null; then
    printf '\n# VS 2022 XML solution format (UE 5.6+)\n*.slnx\n' >> .gitignore
    ok "added *.slnx to .gitignore"
else
    ok "*.slnx already ignored"
fi

# ------------------------------------------------------------
step "Committing ignore + LFS rules BEFORE any asset"
# ------------------------------------------------------------
# This ordering is the entire reason this script exists. LFS only
# captures files matched by .gitattributes at the moment they are
# staged. Retroactive tracking needs a history rewrite.
git add .gitignore .gitattributes
if git diff --cached --quiet; then
    ok "already committed, nothing to do"
else
    git commit -q -m "chore: add gitignore and LFS tracking rules" && ok "committed"
fi

info "active LFS patterns:"
git lfs track 2>/dev/null | tail -n +2 | head -8 | sed 's/^/       /'

# ------------------------------------------------------------
step "Staging project files"
# ------------------------------------------------------------
git add -A
STAGED=$(git diff --cached --name-only | wc -l | tr -d ' ')

if [ "$STAGED" -eq 0 ]; then
    ok "nothing new to stage"
else
    info "$STAGED file(s) staged"
    if [ "$STAGED" -gt 300 ]; then
        warn "that is a lot for a blank project — expected 40 to 80."
        warn "sample of what is staged:"
        git diff --cached --name-only | head -15 | sed 's/^/       /'
        read -r -p "  Commit anyway? [y/N] " reply
        if [[ ! "$reply" =~ ^[Yy]$ ]]; then
            git reset -q
            fail "Staging reset. Nothing was committed."
        fi
    fi
    git commit -q -m "chore: initial ${PROJECT_NAME} project with Day 1 docs" && ok "committed"
fi

# ------------------------------------------------------------
step "Creating dev branch"
# ------------------------------------------------------------
if git show-ref -q --verify refs/heads/dev; then
    git checkout -q dev && ok "dev already existed, switched to it"
else
    git checkout -q -b dev && ok "created and switched to dev"
fi

# ------------------------------------------------------------
step "Tagging day-01"
# ------------------------------------------------------------
if git rev-parse -q --verify refs/tags/day-01 >/dev/null; then
    ok "day-01 tag already exists"
else
    git tag -a day-01 -m "Day 1: scope locked, architecture defined, repo initialized" \
        && ok "tagged day-01"
fi

# ------------------------------------------------------------
step "Summary"
# ------------------------------------------------------------
echo
info "Branch:  $(git rev-parse --abbrev-ref HEAD)"
info "Commits: $(git rev-list --count HEAD)"
info "Tracked: $(git ls-files | wc -l | tr -d ' ') files"
info "LFS:     $(git lfs ls-files 2>/dev/null | wc -l | tr -d ' ') files"
info "Size:    $(git count-objects -vH | awk '/size-pack/{print $2, $3}')"
echo
git log --oneline --decorate | head -5 | sed 's/^/       /'

cat <<'EOF'

============================================================
NEXT

1. Add a private remote and push:
     git remote add origin <url>
     git push -u origin main
     git push origin dev --tags

2. Right-click the .uproject in Explorer and choose
   "Generate Visual Studio project files", then build once.

3. After importing your first models in Week 2, verify LFS
   actually caught them:
     git lfs ls-files | head
   Empty output means LFS is not working. Fix it before
   committing anything else.

RECOVERY, if binaries ever land outside LFS:
     git lfs migrate import --include="*.uasset,*.umap,*.fbx,*.png"
   Rewrites history. Safe on a solo repo. Force-push after.
============================================================
EOF
