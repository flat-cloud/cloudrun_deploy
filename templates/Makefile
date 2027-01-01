# make cloudrun-deploy SERVICE=my-service REGION=us-central1

SERVICE  ?= __SERVICE__
REGION   ?= __REGION__
CLOUDRUN ?= __CLOUDRUN__

cloudrun-deploy:
	$(CLOUDRUN) deploy $(SERVICE) --region $(REGION) --yes

cloudrun-deploy-canary:
	$(CLOUDRUN) deploy $(SERVICE) --region $(REGION) --no-traffic --tag canary --yes

cloudrun-rollback:
	$(CLOUDRUN) rollback $(SERVICE) --region $(REGION)

cloudrun-logs:
	$(CLOUDRUN) logs $(SERVICE) --region $(REGION)

cloudrun-status:
	$(CLOUDRUN) status $(SERVICE) --region $(REGION)

cloudrun-manage:
	$(CLOUDRUN) menu --region $(REGION)

cloudrun-ci:
	gcloud builds submit --config=cloudbuild.yaml

.PHONY: cloudrun-deploy cloudrun-deploy-canary cloudrun-rollback cloudrun-logs cloudrun-status cloudrun-manage cloudrun-ci
