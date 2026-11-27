# Qualité des fiches produits alimentaires au Maroc - pipeline de données avec LLM open source

Pipeline quotidien qui collecte toutes les fiches de produits alimentaires vendus au Maroc depuis l'API ouverte d'Open Food Facts, normalise les listes d'ingrédients écrites en français, arabe, anglais ou espagnol avec un LLM open source (Qwen2.5 servi par Ollama), détecte les allergènes présents dans les ingrédients mais absents de la liste déclarée, et publie un schéma en étoile testé pour piloter la qualité du catalogue.

## Le problème

Un distributeur comme Marjane référence des milliers de produits alimentaires, souvent importés, dont les données arrivent incomplètes ou incohérentes : liste d'ingrédients manquante, absente en arabe, allergènes non déclarés, quantités non normalisées. Ces fiches alimentent le site e-commerce, les filtres « sans gluten » ou « sans lait », et le contrôle à la réception. Une erreur sur un allergène est un risque sanitaire et juridique.

Les questions de l'équipe données produit :

- quelles marques ont les fiches les plus incomplètes, et sur quels critères ?
- quels allergènes sont présents dans les ingrédients sans être déclarés ?
- quelles familles de produits n'ont pas de liste d'ingrédients en arabe ?
- quelles familles sont les plus ultra-transformées ?
- que rapporte réellement le LLM par rapport à de simples règles ?

## Les sources

| Source | API | Contenu | Clé |
|---|---|---|---|
| Open Food Facts | `search.openfoodfacts.org/search` (Search-a-licious, moteur open source d'Open Food Facts) | environ 27 400 fiches de produits vendus au Maroc : marques, catégories, ingrédients (fr, ar, autres langues), allergènes et traces déclarés, additifs, Nutri-Score, NOVA | non |
| LLM open source | API compatible OpenAI exposée par Ollama (`/v1/chat/completions`) | modèle `qwen2.5:7b`, sortie JSON contrainte par un schéma | non (local) |

L'API v2 classique d'Open Food Facts renvoie souvent des erreurs 503 sur les recherches lourdes. Search-a-licious répond en quelques millisecondes et accepte un filtre sur `last_modified_t`, ce qui rend la collecte incrémentale possible.

## Architecture

```mermaid
flowchart LR
    subgraph TF ["Terraform - une seule racine"]
      subgraph collect ["COLLECT"]
        A["Open Food Facts<br/>Search-a-licious"] --> F["Cloud Run function<br/>flc-collect-labels"]
        F <-->|"ingrédients -> anglais<br/>JSON schema"| LLM["LLM open source<br/>Qwen2.5 via Ollama"]
        F -->|"1 fichier NDJSON par table et par run"| G[("GCS<br/>flc-landing-raw")]
        G -->|"load job WRITE_APPEND"| L[("BigQuery<br/>flc_landing")]
      end
      subgraph transform ["TRANSFORM"]
        O["Cloud Composer<br/>food_label_pipeline"] -->|"1. trigger_collect"| F
        O -->|"2. dbt build"| D["dbt"]
        L --> D
        D --> C[("flc_curated")]
        D --> S[("flc_snapshots<br/>SCD2 des fiches")]
        D --> M[("flc_marts<br/>étoile + q1..q5")]
      end
    end
```

Le même code tourne en local : DuckDB remplace BigQuery, un dossier remplace GCS, et Airflow tourne dans Docker. Le choix se fait avec `PIPELINE_BACKEND=local|gcp` côté collecte et `--target local|gcp` côté dbt.

## Collecte incrémentale

- Le moteur de recherche plafonne à 10 000 résultats par requête. La collecte trie donc par date de modification et avance un curseur (`last_modified_t >= dernier vu`) chaque fois qu'une fenêtre est pleine. Le premier run récupère les 27 417 fiches en 70 secondes.
- Les runs suivants ne demandent que les fiches modifiées depuis le dernier watermark (table `collect_runs`), moins une heure de recouvrement.
- Une fiche n'est atterrie que si son numéro de révision (`rev`) est nouveau : relancer un run ne crée aucun doublon.
- Le LLM n'est appelé que pour une liste d'ingrédients jamais vue (hash SHA-256 du texte). Une fiche modifiée sans changement d'ingrédients ne coûte aucun appel.
- Sur un processeur sans GPU, un appel prend 20 à 60 secondes. Chaque run a donc un double budget : un nombre d'appels (150 par défaut) et une durée (90 minutes en local, 45 minutes sur Cloud Run, sous la limite d'une heure de la fonction). Le job s'arrête proprement dès que l'un des deux est atteint, le reste attend le run suivant. La file est triée pour traiter d'abord les textes que les règles comprennent mal (arabe, espagnol, allemand…), puis les produits les plus scannés. Les résultats sont écrits par lots de 25 : un run interrompu ne perd pas son travail.

## Le rôle du LLM

Un modèle de 3 milliards de paramètres testé sur de vraies fiches détectait mal les allergènes et inventait des traces sur du texte arabe bruité. La conception retenue sépare les rôles :

1. le LLM fait ce qu'il fait bien : traduire et normaliser la liste d'ingrédients en anglais, quelle que soit la langue, en séparant ce qui relève de « peut contenir ». Pour chaque ingrédient, il doit citer le passage exact du texte d'origine qu'il a traduit ; le code vérifie que ce passage existe bien dans l'étiquette et écarte sinon l'ingrédient (contrôle d'ancrage contre les hallucinations). La version du prompt est enregistrée avec chaque résultat, et dbt ne lit que la version en vigueur ;
2. la détection des allergènes est faite dans dbt, de façon déterministe et testable, par un lexique en français, anglais et arabe (seed `allergen_lexicon`) appliqué au texte original et à la traduction du LLM ;
3. chaque détection garde sa preuve : `text_only`, `llm_only` ou `text_and_llm`.

Les mentions « peut contenir » et « traces » sont retirées avant la détection, ainsi que les faux amis (beurre de cacao, noix de coco, lait de coco, « sans gluten », maltodextrine…). Les fiches qui ne sont pas alimentaires (cosmétiques mal classés) sont exclues.

## Modèle de données

Couche curated : `curated_products` (dernière révision de chaque fiche, typée), `curated_label_texts` (texte prêt pour la détection), `curated_allergen_checks` (un produit, un allergène déclaré ou détecté).

Schéma en étoile (`flc_marts`) :

| Table | Grain | Contenu |
|---|---|---|
| `fct_product_labels` | une fiche produit | présence des ingrédients, de l'arabe, de la quantité, du Nutri-Score, nombre d'allergènes déclarés, détectés et non déclarés, additifs, NOVA, score de qualité de la fiche |
| `fct_allergen_checks` | un produit, un allergène | déclaré, détecté dans le texte, détecté via le LLM, non déclaré, preuve |
| `dim_product` | un code-barres | nom, quantité, Nutri-Score, NOVA, langue, enrichi ou non par le LLM |
| `dim_brand` | une marque | |
| `dim_category` | une catégorie | catégorie racine et catégorie la plus fine |
| `dim_allergen` | un des 14 allergènes réglementaires | libellés fr, en, ar |
| `dim_date` | un jour de dernière modification | année, trimestre, mois |

Le score de qualité de la fiche part de 100 et retire 40 points sans liste d'ingrédients, 20 sans ingrédients en arabe, 10 sans quantité, 10 sans Nutri-Score, et 15 par allergène non déclaré (30 au plus).

Snapshot SCD2 `snap_product_labels` : nom, marque, quantité, ingrédients, allergènes et traces déclarés, Nutri-Score, NOVA et présence de l'arabe. Une fiche corrigée par les contributeurs ouvre une nouvelle version, ce qui permet de suivre l'amélioration du catalogue dans le temps.

Tests : `unique` et `not_null` sur toutes les clés, `relationships` des deux faits vers chaque dimension, `accepted_values` (Nutri-Score, NOVA, unités, preuves), un test générique d'unicité composite, trois tests singuliers (score entre 0 et 100, cohérence « non déclaré », quantités positives) et `dbt source freshness`.

## Questions métier

| Vue | Question |
|---|---|
| `q1_brand_listing_quality` | Quelles marques ont les fiches les plus faibles, et sur quels critères ? |
| `q2_undeclared_allergens` | Quels allergènes sont le plus souvent présents sans être déclarés ? |
| `q3_arabic_labelling_by_category` | Quelles familles de produits donnent leurs ingrédients en arabe ? |
| `q4_processing_profile` | Quelles familles sont les plus ultra-transformées (NOVA 4) et riches en additifs ? |
| `q5_llm_contribution` | Que rapporte la traduction du LLM par rapport au lexique, selon la langue de la fiche ? |

Résultats (novembre 2026) :

- 27 417 fiches collectées, dont 11 964 fiches alimentaires classées ; 6 517 ont une liste d'ingrédients. Score moyen de qualité des fiches : 52,1 sur 100.
- 900 fiches alimentaires contiennent au moins un allergène absent de la liste déclarée. Les sulfites sont le cas le plus fréquent en proportion (54 % des produits qui en contiennent ne les déclarent pas), le lait en volume (371 produits).
- Selon la famille de produits, entre 0 % (compléments alimentaires) et 9,4 % (alimentation infantile) des fiches donnent leurs ingrédients en arabe.
- Parmi les marques de distributeur, la marque Marjane a 51 fiches, avec un allergène non déclaré dans 25,5 % d'entre elles (par exemple du gluten sur des spaghettis de blé dur et des flocons d'avoine, du lait sur un beurre doux).
- Sur les 246 fiches traduites par le LLM après deux runs, la traduction a trouvé 105 allergènes que le lexique ne voyait pas, presque tous dans des textes en espagnol (39), allemand (26), néerlandais (19) et italien (8). Sur les textes français et anglais, elle n'apporte rien de plus que le lexique. Le contrôle d'ancrage a écarté 89 ingrédients cités sans passage correspondant dans l'étiquette.
- Sur les textes en arabe, la traduction n'ajoute que deux allergènes, et ce sont deux erreurs vérifiées à la main : « فول سوداني » (arachide) traduit par *soybeans*, et un œuf ajouté à un yaourt qui n'en contient pas. Le lexique arabe reste donc la référence pour l'arabe, et ces deux cas montrent pourquoi chaque détection garde sa preuve.

## Orchestration

Le DAG `food_label_pipeline` (`transformation/dags/`) tourne chaque jour :

1. `collect` lance la collecte puis l'enrichissement par le LLM dans la limite du budget : la fonction Cloud Run sur GCP (appel HTTP authentifié), ou `collect/main.py` en local ;
2. `dbt_build` lance `dbt source freshness` puis `dbt build` (seeds, modèles, snapshot et tests dans l'ordre des dépendances).

Une seule exécution à la fois, sans rattrapage des jours passés. Le budget du LLM se règle avec `MAX_LLM_CALLS` et `MAX_LLM_MINUTES`.

## Structure du dépôt

```
food-label-compliance/
├── README.md
├── docker-compose.yml          Airflow local (port 8081), relié à Ollama sur la machine hôte
├── docker/airflow.Dockerfile   image Airflow avec dbt-duckdb et les dépendances de la collecte
├── requirements-dev.txt
├── docs/                       preuve d'exécution du DAG et captures
├── terraform/                  une seule racine pour la collecte et la transformation
│   ├── versions.tf, variables.tf, outputs.tf, main.tf
│   ├── collect.tf              bucket de landing, dataset et tables, fonction, secret du LLM, compte de service
│   └── transformation.tf       datasets dbt, Cloud Composer (optionnel), envoi du DAG et du projet dbt
├── collect/
│   ├── main.py                 point d'entrée : collecte incrémentale puis file d'enrichissement
│   ├── off_client.py           client Search-a-licious, pagination par curseur de date
│   ├── llm_enrich.py           prompt, schéma JSON de sortie, contrôle d'ancrage
│   ├── storage.py              écriture NDJSON (dossier local ou GCS) et chargement (DuckDB ou BigQuery)
│   └── config/                 pipeline.yaml (filtres, budget, modèle) et tables.yaml (schémas), lus par le code et par Terraform
└── transformation/
    ├── dags/food_label_pipeline.py
    └── dbt/
        ├── dbt_project.yml, profiles.yml    cibles local (DuckDB) et gcp (BigQuery)
        ├── models/sources.yml               sources de landing et règles de fraîcheur
        ├── models/curated/                  3 modèles typés
        ├── models/marts/                    2 faits et 5 dimensions
        ├── models/analyses/                 q1 à q5
        ├── snapshots/snap_product_labels.sql
        ├── seeds/                           14 allergènes et lexique fr / en / ar
        ├── macros/                          fonctions compatibles DuckDB et BigQuery, test d'unicité composite
        └── tests/                           tests singuliers
```

## Exécution

Run du 27 novembre 2026 dans Airflow (Docker, backend local, Ollama sur la machine hôte) : `collect` en 1 h 30, dont la collecte incrémentale en moins d'une seconde (1 fiche modifiée depuis le run précédent, aucune nouvelle révision) puis 96 traductions par le LLM avant d'atteindre la limite de 90 minutes. Ensuite, `dbt_build` en 20 secondes, 69 modèles, snapshots et tests sur 69. Il reste 7 847 listes d'ingrédients à traduire, traitées au fil des runs quotidiens. Journal complet : [`docs/preuve_execution_airflow.txt`](docs/preuve_execution_airflow.txt).

### Captures d'écran

**1. Liste des DAG** : le DAG, sa planification, son dernier run et l'état des tâches récentes.

![Liste des DAG](docs/captures/01_liste_dags.png)

**2. Graphe du run** : `collect` puis `dbt_build`, tous les deux en succès.

![Graphe du run](docs/captures/02_graphe_run.png)

**3. Détails du run** : statut, durée, intervalle de données.

![Détails du run](docs/captures/03_details_run.png)

**4. Diagramme de Gantt** : durée de chaque tâche.

![Gantt](docs/captures/04_gantt.png)

**5. Journal de la tâche `collect`** : collecte incrémentale, traductions par lots de 25, arrêt propre à la limite de 90 minutes et résumé du run.

![Journal collect](docs/captures/05_log_collect.png)

**6. Journal de la tâche `dbt_build`** : fin du `dbt build`, tous les modèles et tests en PASS.

![Journal dbt_build](docs/captures/06_log_dbt_build.png)

**7. Code du DAG** tel qu'Airflow l'a chargé.

![Code du DAG](docs/captures/07_code_dag.png)

## Lancer le projet

### En local

```bash
python -m venv .venv && .venv/Scripts/pip install -r requirements-dev.txt
ollama pull qwen2.5:7b

cd collect
python main.py --skip-llm           # premier run : toutes les fiches, sans LLM (environ 1 minute)
python main.py --max-llm-calls 150  # enrichissement par le LLM

cd ../transformation/dbt
dbt build --profiles-dir .
dbt source freshness --profiles-dir .
```

Avec Airflow (Ollama tourne sur la machine hôte) :

```bash
docker compose up -d                # http://localhost:8081
docker compose exec airflow cat /opt/airflow/standalone_admin_password.txt
```

### Sur GCP

Le LLM doit être joignable depuis la fonction : un serveur Ollama ou vLLM hébergé, ou tout fournisseur qui sert un modèle open source derrière une API compatible OpenAI. Son URL est une variable Terraform, sa clé éventuelle un secret.

```bash
gcloud storage buckets create gs://<project>-tfstate --location=europe-west1 --uniform-bucket-level-access
cd terraform
cp terraform.tfvars.example terraform.tfvars
terraform init -backend-config="bucket=<project>-tfstate" -backend-config="prefix=food-label-compliance"
terraform apply
printf '%s' "<cle>" | gcloud secrets versions add flc-llm-api-key --data-file=-
terraform apply -var enable_composer=true           # pour la démo du DAG uniquement
terraform destroy
```

## Coûts

La fonction, GCS et BigQuery coûtent quelques centimes. Cloud Composer est facturé à l'heure tant qu'il existe : il est désactivé par défaut et doit être détruit après la démonstration. Le coût du LLM dépend de l'hébergement choisi ; en local il est nul.

## Limites

- Open Food Facts est une base collaborative : une fiche décrit ce qu'un contributeur a saisi, pas forcément l'emballage réel. Le score mesure la qualité de la donnée produit, ce n'est pas un audit réglementaire.
- La liste d'ingrédients en arabe est très rarement saisie, même quand elle figure sur l'emballage : l'indicateur sous-estime sans doute l'étiquetage réel.
- « Allergène déclaré » signifie présent dans le champ `allergens` d'Open Food Facts. Un allergène « non déclaré » est un écart dans la donnée à vérifier, pas une infraction prouvée.
- Le lexique couvre le français, l'anglais et l'arabe. Les autres langues dépendent de la traduction du LLM, qui n'est faite que dans la limite du budget d'appels de chaque run.
- Le modèle 7B se trompe parfois sur un texte d'OCR très bruité. Chaque détection garde donc sa preuve, pour qu'un humain puisse vérifier.
