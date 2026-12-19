ODIN ?= odin

TEST_PACKAGES := \
	src/lr_sqlite3 \
	src/lr_platform \
	src/lr_model \
	src/lr_db \
	src/lr_sync \
	src/lr_thumb_core \
	src/lr_thumb_db \
	src/lr_output \
	src/lr_cli \
	src/lr_thumb_cli

.PHONY: all build debug release test clean

all: build

build:
	$(ODIN) build cmd/listremo -out:listremo
	$(ODIN) build cmd/listremo_thumb -out:listremo-thumb

debug:
	$(ODIN) build cmd/listremo -debug -define:TRACK_MEMORY=true -out:listremo
	$(ODIN) build cmd/listremo_thumb -debug -define:TRACK_MEMORY=true \
		-out:listremo-thumb

release:
	$(ODIN) build cmd/listremo -o:speed -out:listremo
	$(ODIN) build cmd/listremo_thumb -o:speed -out:listremo-thumb

test:
	@for pkg in $(TEST_PACKAGES); do \
		echo "=== Testing $$pkg ==="; \
		$(ODIN) test $$pkg || exit 1; \
	done

clean:
	rm -f listremo listremo-thumb
