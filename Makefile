.PHONY: test-app test-likes test-contracts test-integration test-tacky feed-server earthquakes-cli swift-tests xcode-project

.PHONY: check-package-tests check-art2slop-schema generate-art2slop-schema test-art2slop-core
.PHONY: generate-art2slop check-art2slop-definitions test-art2slop-definitions
.PHONY: watch-art2slop export-art2slop-xui

test-app:
	docker compose --profile test run --build --rm legacy-app sbt test

check-package-tests:
	python3 scripts/check_package_tests.py

check-art2slop-schema:
	python3 scripts/television_schema.py check

generate-art2slop-schema:
	python3 scripts/television_schema.py generate

test-art2slop-core: check-art2slop-schema
	swift test --package-path Art2SlopCore

generate-art2slop:
	swift run --package-path Art2SlopDefinitions art2slop-codegen generate

watch-art2slop:
	swift run --package-path Art2SlopDefinitions art2slop-codegen watch

export-art2slop-xui:
	swift run --package-path Art2SlopDefinitions art2slop-xui

check-art2slop-definitions:
	swift run --package-path Art2SlopDefinitions art2slop-codegen check

test-art2slop-definitions: check-art2slop-definitions
	swift test --package-path Art2SlopDefinitions

test-likes:
	docker compose --profile test run --rm likes-test

test-contracts:
	docker compose --profile test run --rm contracts-test

.PHONY: test-art2slop-server
# Use a separate project, data volume and ephemeral loopback port for the test accounts.
test-art2slop-server:
	@set -eu; \
	project="tv-test-$$(python3 -c 'import secrets; print(secrets.token_hex(8))')"; \
	export COMPOSE_PROJECT_NAME="$$project" TV_PORT=0 TV_DB_PORT=0; \
	export TV_OPERATOR_PASSWORD="$$(python3 -c 'import secrets; print(secrets.token_hex(24))')"; \
	trap 'docker compose down --volumes' EXIT; \
	docker compose up --build --wait app; \
	docker compose exec -T tv-db psql -h 127.0.0.1 -w -U tv_owner -d tvblaster -X -v ON_ERROR_STOP=1 < app/db/television/verify.sql; \
	address="$$(docker compose port app 9000)"; \
	TV_PORT="$${address##*:}" python3 integration_tests/television/smoke.py

test-integration:
	docker compose --profile test run --rm integration-tests

test-tacky:
	docker compose run --rm likes-test
	
feed-server:
	docker compose up --build postgres feed-server

earthquakes-cli:
	docker compose run --rm earthquakes-cli $(ARGS)

swift-tests:
	docker compose run --rm swift-tests

.PHONY: check-art2slop-wrapped test-art2slop
check-art2slop-wrapped:
	python3 scripts/television_wrapped.py

test-art2slop: check-package-tests check-art2slop-wrapped check-art2slop-definitions
	python3 scripts/test_app_packages.py $(ARGS)

xcode-project: check-package-tests
	cd Demos && xcodegen generate
	python3 scripts/check_package_tests.py --project Demos/art2slop.xcodeproj

.PHONY: test
test:
	swift test
	
.PHONY: format
format:
	swift format --in-place --recursive . 
	
.PHONY: test-docker
test-docker:
	docker-compose run --rm tests
	
.PHONY: format-docker
format-docker:
	docker-compose run --rm format

.PHONY: format-swift
format-swift:
	swift format . --recursive --in-place 

.PHONY: format-kotlin
format-kotlin:
	ktfmt --enable-editorconfig . 
	
.PHONY: test-swift
test-swift:
	swift test

.PHONY: test-swift-docker
test-swift-docker:
	docker-compose run --rm test-swift

.PHONY: format-swift-docker
format-swift-docker:
	docker-compose run --rm format-swift

.PHONY: build-kotlin
build-kotlin:
	./gradlew :witness-annotations:publishToMavenLocal :witness-runtime:publishToMavenLocal :witness-processor:publishToMavenLocal

.PHONY: run-ktor
run-ktor:
	cd examples/ktor-server && gradle clean run --no-daemon --refresh-dependencies

.PHONY: build-android
build-android:
	cd examples/android  && gradle clean assembleDebug --refresh-dependencies --no-daemon

.PHONY: build-kotlin-docker
build-kotlin-docker:
	docker-compose run --rm build-kotlin
        

