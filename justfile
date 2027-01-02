set shell := ["bash", "-euo", "pipefail", "-c"]
set quiet
set no-exit-message

# Build and run selected target(s)
default: run

# Build and run selected target(s) (--logs, --pick, --config <Debug|Release>)
run *args:
    bash scripts/dev.sh run {{args}}

# Build selected target(s) without launching (--pick, --config <Debug|Release>)
build *args:
    bash scripts/dev.sh build {{args}}

# Select or show target(s) (usage: just target [show])
target action="":
    bash scripts/dev.sh target {{action}}

# Clean development DerivedData cache
clean:
    bash scripts/dev.sh clean

# Run automated tests (forwards args to scripts/test.sh)
test *args:
    bash scripts/test.sh {{args}}

# Run release workflow (forwards args to scripts/release.sh)
release *args:
    bash scripts/release.sh {{args}}
