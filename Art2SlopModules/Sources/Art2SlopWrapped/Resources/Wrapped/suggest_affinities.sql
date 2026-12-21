-- What is played after what, for the home screen: ordered transitions
-- between series and files started by hand in one session, as
-- LocalAnalytics.affinities counts them, but in SQL with the app's items.
--   * A session ends after 30 minutes without an event.
--   * Starts by hand of the same item in a row are one run; a transition is a
--     run followed by the next in its session.
--   * confidence is transitions from A to B over runs of A, so a run of A
--     that ends its session counts against it; lift is that confidence over
--     B's share of all runs. A pair needs two transitions and a confidence of
--     at least a quarter.
--   * The anchors are the items started by hand in the 14 days before :end
--     (:end is now). A candidate is scored by the sum, over its anchors, of the
--     confidence after the anchor times the anchor's recency in frecency's
--     terms (up to 4 days 1, then 0.7), and explained by the anchor that adds
--     most. A candidate can itself have been played lately.
-- Rows:
--   after: the :limit best candidates, each with its anchor, the transitions,
--          confidence and lift of the pair; for a series, its latest episode
--          started and whether that was finished.
--   thin:  each anchor with nothing played after it often enough yet, the
--          most recent first, at most :limit, for the app to fill in from
--          transcript topics.
WITH event AS (
    -- The shared base of every Wrapped query: Wrapped's events in
    -- [:start, :end), each placed in the local time it happened. Television
    -- Blaster records the device's UTC offset with every event; older events
    -- use :fallback_offset. Naming the events lets SQLite use the log's
    -- (event, occurred_at) index and skips other apps' events.
    SELECT id, event AS name, properties, occurred_at,
           occurred_at + COALESCE(json_extract(properties, '$.utc_offset'), :fallback_offset) AS local_at
    FROM analytics
    WHERE event IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time', 'search')
      AND occurred_at >= :start AND occurred_at < :end
),
timed AS (
    SELECT id, name, properties, occurred_at, local_at,
           CASE WHEN occurred_at - LAG(occurred_at) OVER (ORDER BY occurred_at, id) <= 1800 THEN 0 ELSE 1 END AS opens
    FROM event
),
sessioned AS (
    SELECT id, name, properties, occurred_at, local_at,
           SUM(opens) OVER (ORDER BY occurred_at, id ROWS UNBOUNDED PRECEDING) AS session
    FROM timed
),
item AS (
    SELECT id, session, name, occurred_at, local_at,
           CASE WHEN json_type(properties, '$.series_name') = 'text' THEN 'series' ELSE 'file' END AS item_type,
           json_extract(properties, '$.series_name') AS series_name,
           json_extract(properties, '$.season') AS season,
           json_extract(properties, '$.episode') AS episode,
           json_extract(properties, '$.media_title') AS media_title,
           json_extract(properties, '$.media_kind') AS media_kind,
           json_extract(properties, '$.origin') AS origin
    FROM sessioned
    WHERE name IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time')
),
keyed AS (
    SELECT *, CASE item_type WHEN 'series' THEN series_name ELSE media_title END AS item_name
    FROM item
    WHERE (item_type = 'series' AND length(trim(series_name)) > 0
           AND typeof(season) = 'integer' AND typeof(episode) = 'integer')
       OR (item_type = 'file' AND typeof(media_title) = 'text' AND length(trim(media_title)) > 0)
),
chosen AS (
    -- Starts by hand: autoplay runs on into the next item in library order,
    -- which says nothing about what the person wants. Older events, which do
    -- not record their origin, count.
    SELECT * FROM keyed
    WHERE name IN ('play_episode', 'play_media') AND COALESCE(origin, 'manual') <> 'autoplay'
),
episode_state AS (
    SELECT item_name AS series_name, season, episode,
           MAX(CASE WHEN name = 'play_episode' THEN occurred_at END) AS last_start,
           MAX(CASE WHEN name = 'episode_finished' THEN occurred_at END) AS last_finish
    FROM keyed
    WHERE item_type = 'series'
    GROUP BY item_name, season, episode
),
latest AS (
    SELECT series_name, season, episode, last_start, last_finish,
           ROW_NUMBER() OVER (PARTITION BY series_name ORDER BY last_start DESC, season DESC, episode DESC) AS recency
    FROM episode_state
    WHERE last_start IS NOT NULL
),
numbered AS (
    SELECT session, item_type, item_name, media_kind, occurred_at, id,
           CASE WHEN LAG(item_type) OVER (PARTITION BY session ORDER BY occurred_at, id) = item_type
                 AND LAG(item_name) OVER (PARTITION BY session ORDER BY occurred_at, id) = item_name
                THEN 0 ELSE 1 END AS opens_run
    FROM chosen
),
run AS (
    SELECT session, item_type, item_name, MAX(media_kind) AS media_kind, MIN(occurred_at) AS started_at,
           MIN(id) AS first_id
    FROM (
        SELECT *, SUM(opens_run) OVER (PARTITION BY session ORDER BY occurred_at, id ROWS UNBOUNDED PRECEDING) AS run_number
        FROM numbered
    )
    GROUP BY session, run_number, item_type, item_name
),
ordered AS (
    SELECT run.*,
           LEAD(item_type) OVER (PARTITION BY session ORDER BY started_at, first_id) AS next_type,
           LEAD(item_name) OVER (PARTITION BY session ORDER BY started_at, first_id) AS next_name
    FROM run
),
runs AS (
    SELECT item_type, item_name, COUNT(*) AS runs FROM run GROUP BY item_type, item_name
),
total AS (
    SELECT COUNT(*) AS runs FROM run
),
transition AS (
    SELECT ordered.item_type AS type_a, ordered.item_name AS name_a,
           ordered.next_type AS type_b, ordered.next_name AS name_b, COUNT(*) AS transitions
    FROM ordered
    WHERE ordered.next_name IS NOT NULL
    GROUP BY ordered.item_type, ordered.item_name, ordered.next_type, ordered.next_name
),
affinity AS (
    SELECT transition.*,
           CAST(transition.transitions AS REAL) / a.runs AS confidence,
           CAST(transition.transitions AS REAL) / a.runs / (CAST(b.runs AS REAL) / total.runs) AS lift
    FROM transition
    JOIN runs AS a ON a.item_type = transition.type_a AND a.item_name = transition.name_a
    JOIN runs AS b ON b.item_type = transition.type_b AND b.item_name = transition.name_b
    CROSS JOIN total
    WHERE transition.transitions >= 2
      AND transition.transitions * 4 >= a.runs
),
anchor AS (
    SELECT item_type, item_name, MAX(media_kind) AS media_kind, MAX(occurred_at) AS last_at,
           CASE WHEN :end - MAX(occurred_at) <= 345600 THEN 1.0 ELSE 0.7 END AS weight
    FROM chosen
    WHERE occurred_at >= :end - 1209600
    GROUP BY item_type, item_name
),
contribution AS (
    SELECT affinity.type_b AS item_type, affinity.name_b AS item_name,
           anchor.item_type AS because_type, anchor.item_name AS because_name,
           anchor.media_kind AS because_kind, anchor.last_at AS because_at,
           affinity.transitions, affinity.confidence, affinity.lift,
           anchor.weight * affinity.confidence AS points
    FROM anchor
    JOIN affinity ON affinity.type_a = anchor.item_type AND affinity.name_a = anchor.item_name
),
weighed AS (
    SELECT *,
           SUM(points) OVER (PARTITION BY item_type, item_name) AS score,
           ROW_NUMBER() OVER (PARTITION BY item_type, item_name
                              ORDER BY points DESC, because_at DESC, because_type, because_name) AS strongest
    FROM contribution
),
result AS (
    SELECT 'after' AS kind, weighed.item_type, weighed.item_name, weighed.score,
           weighed.because_type, weighed.because_name, weighed.because_kind,
           weighed.transitions AS support, weighed.confidence, weighed.lift,
           latest.season, latest.episode,
           CASE WHEN latest.series_name IS NULL THEN NULL
                WHEN latest.last_finish >= latest.last_start THEN 1 ELSE 0 END AS finished,
           weighed.because_at AS last_at,
           ROW_NUMBER() OVER (ORDER BY weighed.score DESC, weighed.item_type, weighed.item_name) AS rank
    FROM weighed
    LEFT JOIN latest ON weighed.item_type = 'series' AND latest.series_name = weighed.item_name
                    AND latest.recency = 1
    WHERE weighed.strongest = 1
    UNION ALL
    SELECT 'thin', item_type, item_name, 0, NULL, NULL, NULL, 0, 0, 0, NULL, NULL, NULL, last_at,
           ROW_NUMBER() OVER (ORDER BY last_at DESC, item_type, item_name)
    FROM anchor
    WHERE NOT EXISTS (
        SELECT 1 FROM affinity WHERE affinity.type_a = anchor.item_type AND affinity.name_a = anchor.item_name
    )
)
SELECT kind, item_type, item_name, score, because_type, because_name, because_kind, support, confidence, lift,
       season, episode, finished, last_at
FROM result
WHERE rank <= :limit
ORDER BY CASE kind WHEN 'after' THEN 0 ELSE 1 END, rank;
