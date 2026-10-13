// Leitor do painel da direita: abre o livro servido em reader://app/book
// (o app entrega os bytes do arquivo local) com o <foliate-view>.
// Setas/clique nas bordas viram pagina; posicao vai pro app via
// webkit.messageHandlers.hbs (pra mostrar "pagina x%").
import './view.js'

const msg = document.getElementById('msg')
const post = m => window.webkit?.messageHandlers?.hbs?.postMessage(m)

try {
    const name = new URLSearchParams(location.search).get('name') || 'livro.epub'
    const res = await fetch('reader://app/book')
    if (!res.ok) throw new Error(`HTTP ${res.status}`)
    const file = new File([await res.blob()], name)
    const view = document.createElement('foliate-view')
    document.body.append(view)
    await view.open(file)
    view.renderer.setAttribute('flow', 'paginated')
    view.renderer.setAttribute('max-column-count', '1')
    msg.remove()
    view.addEventListener('relocate', e => {
        const f = e.detail.fraction
        post({ type: 'relocate', fraction: f ?? 0, label: e.detail.tocItem?.label ?? '' })
    })
    await view.renderer.next()
    const keys = e => {
        if (e.key === 'ArrowLeft' || e.key === 'PageUp') view.goLeft()
        else if (e.key === 'ArrowRight' || e.key === 'PageDown' || e.key === ' ') view.goRight()
    }
    document.addEventListener('keydown', keys)
    // teclas dentro do iframe do livro tambem
    view.addEventListener('load', e => e.detail.doc.addEventListener('keydown', keys))
    // opcoes de leitura vindas do app (tamanho, rolagem, colunas, tema)
    const themes = {
        claro: { bg: '#ffffff', fg: '#1d1d1f' },
        sepia: { bg: '#f4ecd8', fg: '#5b4636' },
        escuro: { bg: '#1e1e1e', fg: '#dddddd' },
    }
    const apply = o => {
        const t = themes[o.theme] ?? (matchMedia('(prefers-color-scheme: dark)').matches
            ? themes.escuro : themes.claro)
        document.body.style.background = t.bg
        view.renderer.setAttribute('flow', o.flow === 'scrolled' ? 'scrolled' : 'paginated')
        view.renderer.setAttribute('max-column-count', String(o.columns ?? 1))
        view.renderer.setAttribute('gap', `${o.margin ?? 6}%`)
        view.renderer.setStyles?.(`
            html { background: ${t.bg} !important; color: ${t.fg} !important;
                   font-size: ${o.fontSize ?? 100}% !important; }
            body { background: transparent !important; color: inherit !important; }
            p, li, blockquote, dd { line-height: ${o.lineHeight ?? 1.5} !important; }
            a:link { color: ${o.theme === 'escuro' ? '#6cb4ff' : '#0b62c4'} !important; }`)
    }
    window.hbs = { left: () => view.goLeft(), right: () => view.goRight(), apply }
    if (window.hbsInitial) apply(window.hbsInitial)
    post({ type: 'ready', title: String(view.book.metadata?.title ?? '') })
} catch (e) {
    msg.textContent = `Não foi possível abrir o livro: ${e.message}`
    post({ type: 'error', message: String(e.message) })
}
