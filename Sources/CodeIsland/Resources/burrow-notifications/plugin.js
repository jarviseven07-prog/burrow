import { host } from '@hermes/plugin-sdk'

export default {
  id: 'burrow-notifications',
  name: 'Burrow',
  register(ctx) {
    const focused = host.state.focusedStoredSessionId
    let timer, routeFrame
    function viewingLocalChat(id) {
      const route = window.location.hash.slice(1).split('?')[0].replace(/^\//, '')
      // In a split view the URL can name the primary chat while the SDK
      // names the focused tile. Settings and other pages are not visits.
      const chatPage = route === id || /^[0-9]{8}_[0-9]{6}_[a-f0-9]{6}$/i.test(route)
      return !!id && chatPage && focused.get() === id && document.hasFocus() && document.visibilityState === 'visible'
        && host.state.connectionId.get() === 'local'
        && host.state.focusedSessionOwner.get()?.connectionId === 'local'
    }
    function viewed() {
      clearTimeout(timer)
      const id = focused.get()
      if (!viewingLocalChat(id)) return
      const stamp = Date.now()
      const send = (at) => ctx.rest('/viewed', {
        method: 'POST', body: { session_id: id, viewed_at: at }
      }).catch(() => {})
      void send(stamp)
      // The UI may finish a turn just before the agent's Stop hook arrives.
      timer = setTimeout(() => {
        if (viewingLocalChat(id))
          void send(Date.now())
      }, 750)
    }
    const stops = [focused.listen(viewed), host.state.busy.listen(viewed)]
    function routeChanged() {
      cancelAnimationFrame(routeFrame)
      routeFrame = requestAnimationFrame(viewed)
    }
    window.navigation?.addEventListener('currententrychange', routeChanged)
    window.addEventListener('hashchange', routeChanged)
    window.addEventListener('focus', viewed)
    document.addEventListener('visibilitychange', viewed)
    ctx.onDispose(() => {
      clearTimeout(timer)
      cancelAnimationFrame(routeFrame)
      window.navigation?.removeEventListener('currententrychange', routeChanged)
      window.removeEventListener('hashchange', routeChanged)
      stops.forEach(stop => stop())
      window.removeEventListener('focus', viewed)
      document.removeEventListener('visibilitychange', viewed)
    })
    viewed()
  }
}
