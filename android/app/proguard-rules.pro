# Room creates the generated database by reflection. Its own rule keeps the class
# but not the constructor, which R8 then removes, and WorkManager crashes at start.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
