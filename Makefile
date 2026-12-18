.PHONY: build install test
build:
	@Scripts/build.sh
install:
	@Scripts/install.sh
test: build
	@Scripts/test.sh --socket
