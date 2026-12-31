using Ryujinx.Cpu.Jit;
using Ryujinx.Memory;
using System;

/// <summary>
/// Guest memory is split into 32 MiB partitions; the end of one also shows the first page of the next.
/// Freeing that first page used to read memory that had just been released, which closed the app.
/// </summary>
static class PartitionBoundaryChecks
{
    private const ulong Boundary = 32UL * 1024 * 1024;
    private const ulong Length = 0x10000;

    public static void Run()
    {
        using MemoryBlock backing = new(Length * 4, MemoryAllocationFlags.Reserve | MemoryAllocationFlags.Mirrorable);
        backing.Commit(0, Length * 4);
        MemoryManagerHostTracked memory = new(backing, 1UL << 32, unsafeMode: false, invalidAccessHandler: null);
        memory.IncrementReferenceCount();

        // The whole second partition is freed, both sides at once, and only its first page.
        Check(memory, unmapStart: Boundary, unmapSize: Length, keepsLeft: true);
        Check(memory, unmapStart: Boundary - Length, unmapSize: Length * 2, keepsLeft: false);
        Check(memory, unmapStart: Boundary, unmapSize: MemoryBlock.GetPageSize(), keepsLeft: true);

        memory.DecrementReferenceCount();
        Console.WriteLine("PASS guest memory partitions: freeing the first page after a 32 MiB boundary, whole or in part, then using it again.");
    }

    private static void Check(MemoryManagerHostTracked memory, ulong unmapStart, ulong unmapSize, bool keepsLeft)
    {
        ulong start = Boundary - Length, end = Boundary + Length;

        for (int round = 0; round < 3; round++)
        {
            // Separate calls, as games make them: one call across the boundary would make a single partition.
            memory.Map(start, 0, Length, MemoryMapFlags.Private);
            memory.Map(Boundary, Length, Length, MemoryMapFlags.Private);
            memory.Write(Boundary - 8, 0x1111UL + (ulong)round);
            memory.Write(Boundary, 0x2222UL + (ulong)round);
            memory.Write(end - 8, 0x3333UL + (ulong)round);

            memory.Unmap(unmapStart, unmapSize);

            if (memory.IsMapped(Boundary)) throw new Exception("The freed page is still mapped.");
            if (keepsLeft && memory.Read<ulong>(Boundary - 8) != 0x1111UL + (ulong)round)
                throw new Exception("Freeing the next partition changed this one.");
            if (unmapStart + unmapSize < end && memory.Read<ulong>(end - 8) != 0x3333UL + (ulong)round)
                throw new Exception("Freeing the first page changed the rest of its partition.");

            // The game maps the same page again.
            memory.Map(Boundary, Length, MemoryBlock.GetPageSize(), MemoryMapFlags.Private);
            memory.Write(Boundary, 0x4444UL);
            if (memory.Read<ulong>(Boundary) != 0x4444UL) throw new Exception("The page cannot be used again.");

            memory.Unmap(start, Length * 2);
        }
    }
}
