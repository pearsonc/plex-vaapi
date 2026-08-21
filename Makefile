.PHONY: help build update test test-fixture test-strict lint clean docker-build docker-up docker-down

# Load environment overrides if present (CONTAINER, FIXTURE_PATH, etc.).
-include .env

IMAGE_NAME    ?= plex-vaapi-amdgpu
IMAGE_TAG     ?= latest
IMAGE         := $(IMAGE_NAME):$(IMAGE_TAG)
CONTAINER     ?= plex-vaapi
FIXTURE_PATH  ?= tests/fixtures/forcetranscode.mov

help:
	@echo "plex-vaapi targets:"
	@echo "  make build         Build the Docker image (always --pull base)"
	@echo "  make update        Rebuild with --pull and bring the container up"
	@echo "  make test          Run the smoke harness (default mode: skips allowed)"
	@echo "  make test-strict   Run the smoke harness in strict mode (CI/self-hosted GPU runner)"
	@echo "  make test-fixture  Generate the MJPEG-in-MOV fixture used by the transcode argv gate"
	@echo "  make lint          Run hadolint and shellcheck"
	@echo "  make clean         Remove the built image and stopped containers"
	@echo "  make docker-build  Alias for build"
	@echo "  make docker-up     Start the container via docker compose"
	@echo "  make docker-down   Stop the container via docker compose"

build:
	docker build --pull -t $(IMAGE) .

docker-build: build

update:
	@command -v docker >/dev/null 2>&1 || { echo "docker not installed"; exit 1; }
	@docker compose version >/dev/null 2>&1 || { echo "docker compose plugin missing"; exit 1; }
	docker compose build --pull
	docker compose up -d --force-recreate

test-fixture:
	bash scripts/generate-test-fixture.sh --output $(FIXTURE_PATH)

test: test-fixture
	bash scripts/test-vaapi.sh --container $(CONTAINER) --fixture $(FIXTURE_PATH)

# test-strict is the CI entry point for the self-hosted GPU runner.
# --strict promotes skips to failures; --include-restart authorises gate 9
# (docker restart of the target container) which strict mode requires.
test-strict: test-fixture
	bash scripts/test-vaapi.sh --container $(CONTAINER) --fixture $(FIXTURE_PATH) --strict --include-restart

lint:
	@command -v hadolint   >/dev/null 2>&1 || { echo "hadolint not installed (see https://github.com/hadolint/hadolint)"; exit 1; }
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck not installed"; exit 1; }
	hadolint Dockerfile
	shellcheck --source-path=SCRIPTDIR custom-cont-init.d/*.sh scripts/*.sh scripts/lib/*.sh

clean:
	-docker image rm $(IMAGE)
	-docker container prune -f

docker-up:
	docker compose up -d

docker-down:
	docker compose down
