import { encodeAbiParameters, keccak256, type Hex } from "viem";

// Include log position and emitter. Equal amounts and repeated events in the same tx stay distinct.
export type Packet = { address: Hex; logIndex: number; topics: readonly Hex[]; data: Hex };
export function packet(log: Packet, tx: Hex, block: bigint) {
  // Ponder historical SQL pads absent topics at the tail with null. Never remove an interior gap.
  const topics = [...log.topics];
  while (topics.length && topics.at(-1) == null) topics.pop();
  if (!topics.length || topics.some(x => !x)) throw Error("Incomplete event");
  return keccak256(encodeAbiParameters(
    [{ type: "address" }, { type: "bytes32" }, { type: "uint256" }, { type: "uint256" },
      { type: "bytes32[]" }, { type: "bytes" }],
    [log.address, tx, block, BigInt(log.logIndex), topics, log.data],
  ));
}
