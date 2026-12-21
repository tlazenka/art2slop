-- Library items that share names and topics written from their transcripts
-- with each anchor, for when there is too little play history to say what
-- goes with it. :anchors_json is an array of {"type": "series" | "file",
-- "name": ...}; a series is its present, playable episodes' words together,
-- and a file is found by its title. Words ignore letter case. A word that most
-- items have says little: one in more than half of the items, and in more
-- than two, is left out. Two items share topics with two words or more; their
-- similarity is the Jaccard index of their words, shrunk for small samples by
-- shared / (shared + 1). At most :limit items for each anchor, the most similar
-- first, each with its three heaviest shared words.
WITH anchor AS (
    SELECT DISTINCT json_extract(value, '$.type') AS item_type, json_extract(value, '$.name') AS item_name
    FROM json_each(:anchors_json)
),
item_media AS (
    SELECT media_id,
           CASE WHEN series_name IS NOT NULL THEN 'series' ELSE 'file' END AS item_type,
           COALESCE(series_name, title) AS item_name
    FROM media_item
    WHERE availability = 'present' AND probe_status = 'playable'
),
item_word AS (
    SELECT item_media.item_type, item_media.item_name, lower(trim(keyword.keyword)) AS word,
           SUM(keyword.weight) AS weight
    FROM item_media
    JOIN media_keyword AS keyword ON keyword.media_id = item_media.media_id
    GROUP BY item_media.item_type, item_media.item_name, lower(trim(keyword.keyword))
),
item_total AS (
    SELECT COUNT(*) AS items FROM (SELECT DISTINCT item_type, item_name FROM item_word)
),
common AS (
    SELECT word
    FROM item_word
    GROUP BY word
    HAVING COUNT(*) > MAX(2, (SELECT items FROM item_total) / 2)
),
word AS (
    SELECT * FROM item_word WHERE word NOT IN (SELECT word FROM common)
),
size AS (
    SELECT item_type, item_name, COUNT(*) AS words FROM word GROUP BY item_type, item_name
),
shared_word AS (
    SELECT anchor.item_type AS anchor_type, anchor.item_name AS anchor_name,
           other.item_type, other.item_name, mine.word, mine.weight + other.weight AS weight
    FROM anchor
    JOIN word AS mine ON mine.item_type = anchor.item_type AND mine.item_name = anchor.item_name
    JOIN word AS other ON other.word = mine.word
                      AND (other.item_type <> mine.item_type OR other.item_name <> mine.item_name)
),
pair AS (
    SELECT anchor_type, anchor_name, item_type, item_name, COUNT(*) AS shared
    FROM shared_word
    GROUP BY anchor_type, anchor_name, item_type, item_name
    HAVING COUNT(*) >= 2
),
scored AS (
    SELECT pair.*,
           CAST(pair.shared AS REAL) / (mine.words + other.words - pair.shared)
             * pair.shared / (pair.shared + 1.0) AS similarity
    FROM pair
    JOIN size AS mine ON mine.item_type = pair.anchor_type AND mine.item_name = pair.anchor_name
    JOIN size AS other ON other.item_type = pair.item_type AND other.item_name = pair.item_name
),
ranked AS (
    SELECT scored.*,
           ROW_NUMBER() OVER (PARTITION BY anchor_type, anchor_name
                              ORDER BY similarity DESC, item_type, item_name) AS rank
    FROM scored
),
heaviest AS (
    SELECT anchor_type, anchor_name, item_type, item_name, word,
           ROW_NUMBER() OVER (PARTITION BY anchor_type, anchor_name, item_type, item_name
                              ORDER BY weight DESC, word) AS position
    FROM shared_word
)
SELECT ranked.anchor_type, ranked.anchor_name, ranked.item_type, ranked.item_name, ranked.shared,
       ranked.similarity,
       MAX(CASE WHEN heaviest.position = 1 THEN heaviest.word END) AS word_1,
       MAX(CASE WHEN heaviest.position = 2 THEN heaviest.word END) AS word_2,
       MAX(CASE WHEN heaviest.position = 3 THEN heaviest.word END) AS word_3
FROM ranked
JOIN heaviest ON heaviest.anchor_type = ranked.anchor_type AND heaviest.anchor_name = ranked.anchor_name
             AND heaviest.item_type = ranked.item_type AND heaviest.item_name = ranked.item_name
WHERE ranked.rank <= :limit
GROUP BY ranked.anchor_type, ranked.anchor_name, ranked.item_type, ranked.item_name, ranked.shared,
         ranked.similarity, ranked.rank
ORDER BY ranked.anchor_type, ranked.anchor_name, ranked.rank;
