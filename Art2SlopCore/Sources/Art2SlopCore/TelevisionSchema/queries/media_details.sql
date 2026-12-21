-- What the library shows from transcripts: every present item, with the
-- title, abstract and fun fact written from its transcript, if any, and up
-- to eight keywords, heaviest first. Items without details have nulls, so a
-- copy elsewhere can drop details that went stale.
SELECT media.media_id,
       media.relative_path,
       title.text AS title,
       abstract.text AS abstract,
       fun.text AS fun_fact,
       (SELECT group_concat(keyword, char(10)) FROM (
            SELECT keyword FROM media_keyword
            WHERE media_keyword.media_id = media.media_id
            ORDER BY weight DESC, keyword
            LIMIT 8
        )) AS keywords
FROM media_item AS media
LEFT JOIN media_summary AS title ON title.media_id = media.media_id AND title.kind = 'title'
LEFT JOIN media_summary AS abstract ON abstract.media_id = media.media_id AND abstract.kind = 'abstract'
LEFT JOIN media_summary AS fun ON fun.media_id = media.media_id AND fun.kind = 'fun_fact'
WHERE media.availability = 'present'
ORDER BY media.relative_path;
