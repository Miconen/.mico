# Web searches kept, and Google behind `g` instead of on every query.
# Keep in step with Web Searches' ActionKeywords in ../settings.json.
.SearchSources |= map(select(.Title | IN("Google", "Wikipedia", "Google Maps",
    "Google Translate", "GitHub", "Google Images", "YouTube")))
| (.SearchSources[] | select(.Title == "Google")).ActionKeyword = "g"
