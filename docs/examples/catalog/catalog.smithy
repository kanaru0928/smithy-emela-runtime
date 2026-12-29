$version: "2"

namespace example.catalog

@httpBearerAuth
service Catalog {
    version: "2026-12-28"
    operations: [ListItems, PutItem, Download, DeleteItem]
    errors: [Denied]
}

@readonly
@paginated(inputToken: "cursor", outputToken: "next", items: "items", pageSize: "limit")
@http(method: "GET", uri: "/items?view=full", code: 200)
operation ListItems {
    input: ListInput
    output: ListOutput
}

structure ListInput {
    @httpQuery("tag") tags: Tags
    @httpQuery("cursor") cursor: String
    @httpQuery("limit") limit: Integer
    @httpQueryParams filters: Filters
}

list Tags { member: String }
map Filters { key: String, value: String }

structure ListOutput {
    @required items: Items
    next: String
}

list Items { member: Item }

structure Item {
    @required id: String
    @jsonName("display_name") displayName: String
    revision: Long
    updated: Timestamp
    hash: Blob
    state: Status
    detail: Detail
    attributes: Attributes
}

enum Status {
    READY = "ready"
    DRAFT = "draft"
}

union Detail {
    text: String
    count: Integer
}

@sparse
map Attributes { key: String, value: String }

@idempotent
@http(method: "PUT", uri: "/items/{id}", code: 200)
operation PutItem {
    input: PutInput
    output: PutOutput
    errors: [Conflict, InvalidItem]
}

structure PutInput {
    @required @httpLabel id: String
    @httpHeader("If-Match") etag: String
    @httpPrefixHeaders("x-meta-") metadata: Filters
    @required item: Item
}

structure PutOutput {
    @httpHeader("ETag") etag: String
    @httpResponseCode status: Integer
    @required item: Item
}

@readonly
@http(method: "GET", uri: "/files/{key+}", code: 200)
operation Download {
    input: FileInput
    output: FileOutput
}

structure FileInput {
    @required @httpLabel key: String
}

structure FileOutput {
    @required @httpPayload data: Blob
}

@idempotent
@http(method: "DELETE", uri: "/items/{id}", code: 204)
operation DeleteItem {
    input: DeleteInput
}

structure DeleteInput {
    @required @httpLabel id: String
}

@error("client")
@httpError(400)
structure Conflict { @required message: String }

@error("client")
@httpError(400)
structure InvalidItem { @required message: String }

@error("client")
@httpError(403)
structure Denied { @required message: String }
