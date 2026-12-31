/** Read access to the factory's artifacts, by id. Nothing here writes to the factory. */
export interface FactoryArtifacts {
  /**
   * The factory's title of the artifact `id`, or null when it is unknown, forbidden, too large to read or the factory cannot be
   * reached (the caller cannot tell them apart and does not need to). The content is the Console's page, never Iris's copy.
   */
  title(id: string): Promise<string | null>;
}
