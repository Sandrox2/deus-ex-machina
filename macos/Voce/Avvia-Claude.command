#!/bin/zsh -l
# Start Claude in a dedicated interactive Terminal session, with the user's own environment.
cd "$HOME" || exit 1
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v claude >/dev/null; then
    echo "Claude Code non trovato. Controlla l'installazione di claude."
    exit 1
fi
# --nuova comes from the menu: the user wants a fresh session, and voce_apri there takes the voice over.
if [[ "$1" != "--nuova" ]] && /usr/bin/curl --noproxy '*' -sf --max-time 2 http://127.0.0.1:18770/coda >/dev/null; then
    echo "Voce ha già una sessione attiva."
    exit 0
fi
# A spoken conversation wants quick answers: a lighter model at medium effort.
exec claude --model sonnet --effort medium 'Attiva la skill voce, chiama voce_apri e resta su voce_ascolta. Uso Voce.app. A ogni saluto o prova del microfono rispondi brevemente con voce_rispondi. Chiudi solo su richiesta esplicita.'
