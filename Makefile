IMAGE := hub.osg-htc.org/brian.aydemir/routeviews-sync
VERSION := $(shell date +"%Y%m%d-%H%M")

.PHONY: build

build:
	docker build . -t $(IMAGE):$(VERSION) --pull --no-cache
