.PHONY: up offline online destroy

# Creates the installation, or applies changes to it.
up:
	@cd apps/cli && mix pumphouse.up

# Shows the offline page on every site and stops everything that costs money by the hour.
offline:
	@cd apps/cli && mix pumphouse.offline

# Brings everything back. FORCE=1 removes the offline page even if something is not healthy.
online:
	@cd apps/cli && FORCE=$(FORCE) mix pumphouse.online

# Deletes one project for good, including its GitHub repo: make destroy PROJECT=<name>
destroy:
	@cd apps/cli && PROJECT=$(PROJECT) mix pumphouse.destroy
