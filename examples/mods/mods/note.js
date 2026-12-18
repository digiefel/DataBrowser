// The mod of the view type `Note`, which the mod describes itself: its views keep one state, `text`,
// which starts empty. The mod draws a text field that shows `text`, and writes each change of it. The
// windows of one note follow each other's changes.
export default {
  view: 'Note',
  state: { text: '' },
  render(el, rt, view) {
    const field = document.createElement('textarea')
    field.placeholder = 'Write a note'
    field.style.cssText = 'width: 100%; height: 100%; box-sizing: border-box; border: 0; padding: 8px; font: inherit; resize: none'
    el.replaceChildren(field)
    rt.subscribe(view.state.text, async () => {
      const reply = await rt.read(view.state.text)
      // The window that is being typed in keeps its own text and cursor.
      if (document.activeElement !== field && reply.kind === 'text') field.value = reply.text
    })
    field.oninput = () => rt.write(view.state.text, field.value)
  },
}
