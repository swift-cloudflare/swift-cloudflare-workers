import CloudflareWorkers

/// Changes a page from another server on its way to the client.
func rewrite(_ url: String, name: String, cache: KVNamespace) async throws -> Response {
  let page = try await Fetcher.global.open(Request(url: url))
  return try HTMLRewriter()
    .onElement("a[href]") { link in
      let attributes = try link.attributes.map { "\($0.name)=\($0.value)" }.joined(separator: " ")
      try link.setAttribute("title", attributes)
      try link.setAttribute("href", rawValue: (link.attribute("href") ?? "") + "?a=\"1\"")
      try link.setAttribute("data-name", "\(name)&#58;")
      try link.removeAttribute("id")
    }
    .onElement("h1") { heading in
      // Reads something while the page waits.
      try await cache.put("page", "from KV")
      try heading.append(.text(" <\(name)>"))
      try heading.insertAfter(.html("<p>\(try await cache.get("page") ?? "")</p>"))
      try heading.setTagName("h2")
      try heading.onEndTag { tag in try tag.insertAfter(.text(try tag.name)) }
    }
    .onElement("script") { try $0.remove() }
    .onElement("b") { try $0.removeAndKeepContent() }
    .onElement("i") { element in
      do { try element.setTagName("a b") } catch { try element.setInnerContent("refused") }
    }
    .onText("title") { text in
      if text.isLast { try text.insertAfter(.text(" & more")) }
    }
    .onComment { comment in try comment.setText("\(try comment.text)?") }
    .onEnd { try $0.append(.html("<!--end-->")) }
    .transform(Response(status: page.status, headers: page.headers, stream: page.stream))
}

func breakPage() throws -> Response {
  try HTMLRewriter().onElement("p") { _ in throw NotAllowed() }.transform(Response("<p>a</p>after", contentType: "text/html"))
}
