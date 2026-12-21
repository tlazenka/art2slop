(() => {
    if (!window.EventSource) return

    const changes = document.currentScript.dataset.changes
    const status = document.getElementById('live-status')
    const regions = document.querySelectorAll('#totals, #frequent-events, #query-results')
    const form = document.querySelector('form')
    const custom = form.dataset.customQuery === 'true'
    const url = custom ? form.action : document.getElementById('overview').href
    const options = {cache: 'no-store'}
    if (custom) {
        // Keep the CSRF token and the server-rendered SQL, even if the browser restored a draft.
        options.method = 'POST'
        options.body = new URLSearchParams(new FormData(form))
        options.body.set('sql', form.elements.sql.defaultValue)
    }

    let stream
    let busy = false
    let pending = false

    function show(label) {
        status.hidden = false
        status.toggleAttribute('data-live', label === 'Live')
        if (status.textContent !== label) status.textContent = label
    }

    // Collapse bursts into a single request, with at most one follow-up while fetching.
    function schedule(delay = 200) {
        if (busy) {
            pending = true
        } else {
            busy = true
            setTimeout(refresh, delay)
        }
    }

    async function refresh() {
        pending = false
        try {
            const response = await fetch(url, options)
            if (response.status >= 400 && response.status < 500) {
                stream.close()
                show('Paused')
                return
            }
            if (!response.ok) throw new Error('Dashboard unavailable')
            const page = new DOMParser().parseFromString(await response.text(), 'text/html')
            regions.forEach(region => {
                const next = page.getElementById(region.id)
                if (!region.isEqualNode(next)) region.replaceChildren(...next.childNodes)
            })
            if (stream.readyState === EventSource.OPEN) show('Live')
            busy = false
            if (pending) schedule()
        } catch {
            show('Retrying')
            busy = false
            schedule(5000)
        }
    }

    function connect() {
        show('Connecting')
        stream = new EventSource(changes)
        stream.onmessage = () => schedule()
        stream.onerror = () => show(stream.readyState === EventSource.CLOSED ? 'Paused' : 'Reconnecting')
    }

    window.addEventListener('pagehide', () => stream.close())
    window.addEventListener('pageshow', event => {
        if (event.persisted) connect()
    })
    connect()
})()
