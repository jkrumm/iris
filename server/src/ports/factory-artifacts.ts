/** A document the software factory stores, as Iris shows it: the factory's title and format, the file as is. */
export interface FactoryDocument {
  title: string;
  format: "markdown" | "html";
  bytes: Uint8Array;
}

/** One figure of a view as the factory read it. */
export type ViewScalar = string | number | boolean | null;

/** What became of one binding of a block: `ok`, or why a figure is missing (`no_such_path`, `read_failed`). */
export interface ViewBinding {
  label: string;
  status: string;
}

interface ViewBlockBase {
  title?: string | undefined;
  /** `degraded`: a binding did not resolve and the block's own fields are absent. */
  status: "ok" | "degraded";
  bindings: ViewBinding[];
}

/** One block of a resolved view, as the factory's `GET /v1/artifacts/:id/view` answers it (the fields Iris reads). */
export type ViewBlock =
  | (ViewBlockBase & { block: "Headline" | "Text"; text?: string | undefined })
  | (ViewBlockBase & {
      block: "StatRow";
      stats?: { label: string; value: ViewScalar; unit?: string | undefined }[] | undefined;
    })
  | (ViewBlockBase & {
      block: "BarList";
      unit?: string | undefined;
      rows?: { label: ViewScalar; value: number }[] | undefined;
    })
  | (ViewBlockBase & {
      block: "Lines";
      series?: { label: string; points: { x: ViewScalar; y: number }[] }[] | undefined;
    })
  | (ViewBlockBase & {
      block: "Heatmap";
      cells?: { x: ViewScalar; y: ViewScalar; value: number }[] | undefined;
    })
  | (ViewBlockBase & {
      block: "DataTable";
      columns?: string[] | undefined;
      rows?: ViewScalar[][] | undefined;
    })
  | (ViewBlockBase & { block: "ChainView" });

/** A view's figures, read: its title and its blocks in order. */
export interface ViewAnswer {
  title: string;
  blocks: ViewBlock[];
}

/** A view artifact: the factory's title and the figures as of the read (the factory has no show spec to give). */
export interface FactoryView {
  title: string;
  view: ViewAnswer;
}

/** A document over the byte cap: its title and size, no content. */
export interface FactoryDocumentTooLarge {
  tooLarge: true;
  title: string;
  bytes: number;
}

/** Read access to the factory's artifacts, by id. Nothing here writes to the factory. */
export interface FactoryArtifacts {
  /**
   * The artifact `id` (a view comes as its figures, `FactoryView`), or null when it is unknown, forbidden or the factory cannot be reached (the caller cannot tell them
   * apart and does not need to). A document larger than `maxBytes` comes back as `tooLarge`, without its content.
   */
  read(
    id: string,
    opts: { maxBytes: number },
  ): Promise<FactoryDocument | FactoryView | FactoryDocumentTooLarge | null>;
  /** Where the owner opens the artifact in the Console. */
  consoleUrl(id: string): string;
}
