.PHONY: check format install

# Проверки идут по явным путям роли, а не по `.`: в рабочем каталоге
# живут локальные окружения и кэши, не входящие в репозиторий.
YAML_PATHS = tasks defaults handlers meta molecule .github requirements.yml

check:
	yamlfmt -lint $(YAML_PATHS)
	yamllint $(YAML_PATHS)
	ansible-lint .

format:
	yamlfmt $(YAML_PATHS)

install:
	ansible-galaxy collection install -r requirements.yml

setup:
	pre-commit install
