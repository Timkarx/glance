const string = {
  type: "string",
  minLength: 1,
  maxLength: 180,
  pattern: "^[^\\u0000-\\u001f]+$",
};
const object = (properties, required = Object.keys(properties)) => ({
  type: "object",
  properties,
  required,
  additionalProperties: false,
});
const list = (items, maxItems = 30) => ({
  type: "array",
  items,
  minItems: 1,
  maxItems,
});
const choice = (...values) => ({ type: "string", enum: values });
const location = object(
  {
    path: {
      ...string,
      maxLength: 1024,
      description: "Repository-relative file path",
    },
    line: {
      type: "integer",
      minimum: 1,
      description: "One-based declaration or source line",
    },
    character: {
      type: "integer",
      minimum: 0,
      description: "Zero-based UTF-16 column of the identifier",
    },
  },
  ["path", "line"],
);
const operation = {
  symbol: { ...string, description: "Enclosing symbol name, qualified when useful. Use 'Module scope' for top-level operations." },
  label: { ...string, description: "Brief explanation of what happens here, without repeating the symbol name." },
  location: object({
    path: location.properties.path,
    startLine: { type: "integer", minimum: 1, description: "First line of the smallest contiguous range performing this operation (one-based)." },
    endLine: { type: "integer", minimum: 1, description: "Last line, inclusive. Equal to startLine for one line." },
  }),
};
const identifierLocation = object(location.properties);

export const viewTools = {
  call_tree: {
    description:
      "Show callers or callees from the editor's LSP. Point at the function identifier.",
    input: object(
      {
        title: string,
        location: identifierLocation,
        direction: choice("callers", "callees"),
        depth: { type: "integer", minimum: 1, maximum: 4 },
      },
      ["title", "location", "direction"],
    ),
  },
  locations: {
    description:
      "Show an unordered set of labeled source links grouped by file.",
    input: object({ title: string, locations: list(object(operation)) }),
  },
  walkthrough: {
    description:
      "Guide the reader through one ordered execution path. Identify each step's runtime from evidence such as client entry points, server routes or Lambda event bindings. Use Other for a known different runtime, Unknown when uncertain.",
    input: object({ title: string, steps: list(object({
      ...operation,
      environment: choice("Server", "Lambda", "Browser", "Other", "Unknown"),
    })) }),
  },
  diagram: {
    description:
      "Show labeled relationships between components; link nodes to source where useful.",
    input: object({
      title: string,
      nodes: list(
        object({ id: string, label: string, location }, ["id", "label"]),
      ),
      edges: list(object({ from: string, to: string, label: string }), 60),
    }),
  },
  type_layout: {
    description:
      "Inspect a type declaration's fields or compiler-reported byte layout. Point at the type name.",
    input: object({
      title: string,
      location: identifierLocation,
      mode: choice("fields", "bytes"),
    }),
  },
};

export const toolName = (kind) => `glance_show_${kind}`;
const kinds = new Map(
  Object.keys(viewTools).map((kind) => [toolName(kind), kind]),
);

export function completedViews(messages) {
  return messages.flatMap((message) =>
    (message.content || []).flatMap((part) => {
      const kind = kinds.get(part.name);
      return part.type === "tool" && kind && part.state?.status === "completed"
        ? [{ kind, data: part.state.input }]
        : [];
    }),
  );
}

export async function validateView(kind, input, checkLocation) {
  if (kind === "diagram") {
    const ids = new Set(input.nodes.map((node) => node.id));
    if (ids.size !== input.nodes.length)
      throw new Error("Diagram node IDs must be unique");
    if (input.edges.some(({ from, to }) => !ids.has(from) || !ids.has(to))) {
      throw new Error("Every diagram edge must reference declared nodes");
    }
  }
  const entries = input.locations || input.steps || input.nodes || [input];
  for (const entry of entries) {
    if ((kind === "walkthrough" || kind === "locations") && entry.location.endLine < entry.location.startLine) {
      throw new Error("endLine must be greater than or equal to startLine");
    }
    if (entry.location) await checkLocation(entry.location);
  }
}
