# Raccourcis du TD2. Prérequis : docker (compose), aws (AWS CLI), k6, node 20+, zip.
# L'AWS CLI parle à LocalStack : AWS_ENDPOINT_URL (défini ici et dans .env.example) et --endpoint-url explicite
# (l'AWS CLI v1 ignore AWS_ENDPOINT_URL pour SQS).
export AWS_ENDPOINT_URL ?= http://localhost:4566
export AWS_ACCESS_KEY_ID ?= test
export AWS_SECRET_ACCESS_KEY ?= test
export AWS_DEFAULT_REGION ?= eu-west-3
AWS ?= $(if $(AWS_CMD),$(AWS_CMD),aws --endpoint-url $(AWS_ENDPOINT_URL))

up:        ## démarre LocalStack (docker compose)
	docker compose up -d
	@until $(AWS) sts get-caller-identity >/dev/null 2>&1; do sleep 1; done; echo "LocalStack prêt."

down:      ## arrête LocalStack et efface son état
	docker compose down -v

reset:     ## repart d'un LocalStack vide (puis make bootstrap et make deploy)
	docker compose down -v
	$(MAKE) up

bootstrap: ## crée les ressources (à écrire : scripts/bootstrap.sh)
	bash scripts/bootstrap.sh

deploy:    ## déploie create-order et process-order (scripts/deploy.sh fourni, relançable)
	bash scripts/deploy.sh

load:      ## charge k6 : 50 req/s pendant 60 s
	k6 run -e URL=$$($(AWS) lambda list-function-url-configs --function-name create-order --query 'FunctionUrlConfigs[0].FunctionUrl' --output text) loadtest/k6.js

smoke:     ## tests de fumée : 202/400, doublon, DLQ (SMOKE_DLQ=0 pour sauter le test lent)
	bash scripts/smoke.sh

# --- TD3 : Terraform (infra/envs/dev), puis cluster k3d et Argo CD (Partie B)
TF := terraform -chdir=infra/envs/dev
CLUSTER ?= flashticket

infra:     ## Partie A : construit create-order puis terraform apply (remplace bootstrap + deploy)
	cd functions/create-order && { [ -d node_modules ] || npm ci --silent; } && npm run --silent build
	$(TF) init -input=false >/dev/null
	$(TF) apply -auto-approve -input=false

rebuild:   ## Partie A, étape 5 : LocalStack vide, terraform apply, make smoke, le tout chronométré
	bash scripts/rebuild.sh

image:     ## construit la sonde et l'importe dans k3d
	docker build -t orders-probe:td3 orders-probe
	k3d image import orders-probe:td3 -c $(CLUSTER)

cluster:   ## crée le cluster k3d
	k3d cluster create $(CLUSTER) --agents 1
	$(MAKE) dns

dns:       ## pods -> LocalStack : *.localhost.localstack.cloud résout vers host.k3d.internal
	kubectl apply -f k3d/coredns-localstack.yaml
	kubectl -n kube-system rollout restart deploy/coredns
	kubectl -n kube-system rollout status deploy/coredns --timeout=120s

argocd:    ## installe Argo CD (manifestes officiels)
	kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -n argocd --server-side -f argocd/install.yaml
	kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
	@echo "Mot de passe admin : kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"

gitea:     ## serveur Git du cluster pour flashticket-gitops (compte de test : GITEA_USER/GITEA_PASSWORD dans .env)
	kubectl apply -f k3d/gitea.yaml
	kubectl -n gitea rollout status deploy/gitea --timeout=300s
	. ./.env && kubectl -n gitea exec deploy/gitea -- gitea admin user create --username "$$GITEA_USER" \
	  --password "$$GITEA_PASSWORD" --email flashticket@flashticket.local --admin --must-change-password=false || true
	@echo "Pousser : kubectl -n gitea port-forward svc/gitea-http 3000:3000, remote http://localhost:3000/flashticket/flashticket-gitops.git"

panne:     ## Partie C : coupe create-order 10 min et relève l'alerte (port-forward Prometheus sur 9090 requis)
	bash scripts/panne.sh

.PHONY: up down reset bootstrap deploy load smoke infra rebuild image cluster dns argocd gitea panne
