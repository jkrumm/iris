/** A document the software factory stores, as Iris shows it: the factory's title and format, the file as is. */
export interface FactoryDocument {
  title: string;
  format: "markdown" | "html";
  bytes: Uint8Array;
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
   * The artifact `id`, or null when it is unknown, forbidden or the factory cannot be reached (the caller cannot tell them
   * apart and does not need to). A document larger than `maxBytes` comes back as `tooLarge`, without its content.
   */
  read(
    id: string,
    opts: { maxBytes: number },
  ): Promise<FactoryDocument | FactoryDocumentTooLarge | null>;
  /** Where the owner opens the artifact in the Console. */
  consoleUrl(id: string): string;
}
