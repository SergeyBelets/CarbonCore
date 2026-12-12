// Public read API: GraphQL over the indexed tables (read-only).

import { db } from "ponder:api";
import schema from "ponder:schema";
import { Hono } from "hono";
import { cors } from "hono/cors";
import { graphql } from "ponder";

const app = new Hono();
app.use("/graphql", cors());
app.use("/graphql", graphql({ db, schema }));

export default app;
