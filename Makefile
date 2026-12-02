# RTL-to-GDSII on SKY130 with LibreLane.
# Run these targets inside the LibreLane nix-shell (see README.md).
#
#   make flow                     harden the default design
#   make flow ARGS="-c CLOCK_PERIOD=10"   same, overriding one setting for this run
#   make summary                  layout picture + results table into README.md
#   make view                     open the final layout in KLayout
#   make flow DESIGN=<folder>     work on another design folder

DESIGN ?= fluid_level_controller
CONFIG := $(DESIGN)/config.yaml
ARGS   ?=

.PHONY: help flow summary view view-openroad clean

help:
	@echo "make flow      RTL -> GDSII for $(DESIGN) (a few minutes)"
	@echo "make summary   copy the layout picture and fill the results table in README.md"
	@echo "make view      open the final layout in KLayout"
	@echo "make clean     delete $(DESIGN)/runs"

flow:
	librelane $(CONFIG) $(ARGS)

summary:
	python3 scripts/summarize_run.py $(DESIGN)

view:
	librelane --last-run --flow OpenInKLayout $(CONFIG)

view-openroad:
	librelane --last-run --flow OpenInOpenROAD $(CONFIG)

clean:
	rm -rf $(DESIGN)/runs
