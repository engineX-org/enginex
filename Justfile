# Run every lint and check (the same command runs in CI)
lint:
    prek run --all-files

# Install the git hooks
hooks:
    prek install

test:
    zig build test

# Check a PR title and description: just check-pr "area: summary" body.md
check-pr title body_file base="origin/main":
    PR_TITLE={{quote(title)}} PR_BODY="$(cat {{quote(body_file)}})" lint/scripts/check-pr-message.sh {{base}}

# Build the API reference, test the snippets, build the guide and open it in a browser
docs:
    zig build docs
    zig build docs-test
    mdbook build docs --open
