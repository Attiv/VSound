package app.localmusic.android;

import org.json.JSONArray;
import org.json.JSONObject;
import java.util.*;

final class PlayQueue {
    final ArrayList<String> items=new ArrayList<>(), history=new ArrayList<>(), forward=new ArrayList<>(), remaining=new ArrayList<>();
    String current=null;
    boolean shuffled=false;
    int repeat=1; // 0 = in order, 1 = all, 2 = one.

    void start(String choice,List<String> scope) {
        items.clear();items.addAll(new LinkedHashSet<>(scope));
        if(!items.contains(choice))items.add(choice);
        current=choice;history.clear();forward.clear();resetShuffle();
    }

    void jump(String id) {
        if(!items.contains(id)||Objects.equals(current,id))return;
        if(current!=null)history.add(current);
        current=id;remaining.remove(id);forward.clear();
    }

    void toggleShuffle() {shuffled=!shuffled;forward.clear();resetShuffle();}
    void cycleRepeat() {repeat=(repeat+1)%3;}
    private void resetShuffle() {
        remaining.clear();remaining.addAll(items);remaining.remove(current);Collections.shuffle(remaining);
    }

    void playNext(String id) {
        if(Objects.equals(current,id))return;
        items.remove(id);items.add(items.indexOf(current)+1,id);
        remaining.remove(id);remaining.add(0,id);
        forward.remove(id);if(!forward.isEmpty())forward.add(id);
    }

    void remove(String id) {
        if(Objects.equals(current,id))return;
        items.remove(id);remaining.remove(id);history.removeIf(id::equals);forward.removeIf(id::equals);
    }

    ArrayList<String> upcoming() {
        LinkedHashSet<String> found=new LinkedHashSet<>();
        for(int i=forward.size()-1;i>=0;i--)found.add(forward.get(i));
        if(shuffled)found.addAll(remaining);else found.addAll(items.subList(items.indexOf(current)+1,items.size()));
        found.remove(current);
        return new ArrayList<>(found);
    }

    String next(boolean automatic) {
        if(items.isEmpty())return null;
        if(automatic&&repeat==2&&current!=null)return current;
        String next=null;
        if(!forward.isEmpty())next=forward.remove(forward.size()-1);
        else if(shuffled){
            if(remaining.isEmpty()) {
                if(repeat!=1)return null;
                resetShuffle();
                if(remaining.isEmpty())return current;
            }
            next=remaining.remove(0);
        } else {
            int j=items.indexOf(current)+1;
            if(j<items.size())next=items.get(j);
            else if(repeat==1)next=items.get(0);
        }
        if(next==null)return null;
        remaining.remove(next);
        if(current!=null&&!current.equals(next))history.add(current);
        current=next;return next;
    }

    String previous() {
        if(!history.isEmpty()){
            if(current!=null)forward.add(current);
            current=history.remove(history.size()-1);
        }
        else if(!shuffled&&items.indexOf(current)>0){
            forward.add(current);current=items.get(items.indexOf(current)-1);
        }
        return current;
    }

    void retain(Set<String> valid) {
        items.retainAll(valid);remaining.retainAll(valid);history.retainAll(valid);forward.retainAll(valid);
        if(!valid.contains(current))current=null;
    }

    JSONObject json(long position) throws Exception {
        return new JSONObject().put("ids",new JSONArray(items)).put("history",new JSONArray(history))
                .put("forward",new JSONArray(forward)).put("remaining",new JSONArray(remaining))
                .put("current",current==null?JSONObject.NULL:current).put("shuffled",shuffled)
                .put("repeat",repeat).put("position",position);
    }

    static PlayQueue read(JSONObject from) {
        PlayQueue q=new PlayQueue();
        append(q.items,from.optJSONArray("ids"));append(q.history,from.optJSONArray("history"));
        append(q.forward,from.optJSONArray("forward"));append(q.remaining,from.optJSONArray("remaining"));
        q.current=from.isNull("current")?null:from.optString("current",null);
        if(!q.items.contains(q.current))q.current=null;
        q.shuffled=from.optBoolean("shuffled");
        q.repeat=Math.max(0,Math.min(2,from.optInt("repeat",1)));
        return q;
    }

    private static void append(ArrayList<String> out,JSONArray in) {
        if(in!=null)for(int i=0;i<in.length();i++){
            String value=in.optString(i,null);
            if(value!=null)out.add(value);
        }
    }
}
