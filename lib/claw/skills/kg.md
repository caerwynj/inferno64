---
name: kg
description: Query, populate, and run RDFS/Datalog reasoning over the 9P Knowledge Graph server (/n/kg, registered as resource kg).
trigger: user asks to query the knowledge graph, run SPARQL queries, load Turtle/RDF models, or run RDFS/Datalog reasoning
user-invocable: true
---

# Skill: kg — 9P Knowledge Graph File Server (`kgfs(4)`)

`kgfs` serves an RDF/SPARQL 1.1 + RDFS/Datalog knowledge graph at `/n/kg` (registered in `/mnt/registry` with `resource kg proto styx auth none`).

## Files in `/n/kg`

- `/n/kg/stats` — Read triple count, distinct subjects/predicates, and last reasoning stats.
- `/n/kg/query` — Write a SPARQL 1.1 query (`PREFIX`, `SELECT [DISTINCT]`, `OPTIONAL`, `FILTER`, `GROUP BY`, `COUNT`, `ORDER BY`, `LIMIT`, `INSERT DATA`); then read tab-separated results.
- `/n/kg/load` — Write `file /path/to/model.ttl`, `obsidian /usr/inferno/obsidian.db`, or raw Turtle triples; then read the load summary.
- `/n/kg/reason` — Write `rdfs` (runs transitive `subClassOf`/`subPropertyOf`, `domain`/`range`, and type inheritance to fixpoint) or custom Datalog rules (`?x pred ?z :- ?x p1 ?y . ?y p2 ?z`); then read the entailment count.

## Examples

```sh
# Check KG statistics:
cat /n/kg/stats

# Load the Obsidian vault into the knowledge graph:
echo 'obsidian /usr/inferno/obsidian.db' > /n/kg/load
cat /n/kg/load

# Run RDFS forward-chaining reasoning:
echo 'rdfs' > /n/kg/reason
cat /n/kg/reason

# Count notes per topic with SPARQL 1.1 GROUP BY + ORDER BY:
echo 'SELECT ?t (COUNT(?n) AS ?cnt) WHERE { ?n vault:hasTopic ?t } GROUP BY ?t ORDER BY DESC(?cnt) LIMIT 10' > /n/kg/query
cat /n/kg/query

# Find linked notes matching a regex filter:
echo 'SELECT ?title ?target WHERE { ?n vault:title ?title . ?n vault:linksToTitle ?target . FILTER (REGEX(?title, "Inferno|Homelab")) } LIMIT 20' > /n/kg/query
cat /n/kg/query
```
