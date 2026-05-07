.PHONY: help build test clean lint docker-build docker-up docker-down

IMAGE_NAME ?= plex-vaapi-amdgpu
IMAGE_TAG  ?= latest
IMAGE      := $(IMAGE_NAME):$(IMAGE_TAG)

help:
	@echo "plex-vaapi targets:"
	@echo "  make build         Build the Docker image"
	@echo "  make test          Run smoke tests against the image (placeholder)"
	@echo "  make lint          Run hadolint and shellcheck"
	@echo "  make clean         Remove the built image and stopped containers"
	@echo "  make docker-build  Alias for build"
	@echo "  make docker-up     Start the container via docker compose"
	@echo "  make docker-down   Stop the container via docker compose"

build:
	docker build -t $(IMAGE) .

docker-build: build

test:
	@docker image inspect $(IMAGE) >/dev/null 2>&1 \
		|| { echo "FAIL: $(IMAGE) not built; run make build first" && exit 1; }
	@echo "OK: $(IMAGE) present"
	@echo "Smoke test harness lands in master plan Phase work; placeholder verifies build artefact only."

lint:
	@command -v hadolint   >/dev/null 2>&1 || { echo "hadolint not installed (see https://github.com/hadolint/hadolint)"; exit 1; }
	@command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck not installed"; exit 1; }
	hadolint Dockerfile
	shellcheck custom-cont-init.d/*.sh

clean:
	-docker image rm $(IMAGE)
	-docker container prune -f

docker-up:
	docker compose up -d

docker-down:
	docker compose down
