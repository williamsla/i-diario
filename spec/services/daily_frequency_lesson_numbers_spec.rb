require 'spec_helper'

RSpec.describe DailyFrequencyLessonNumbers, type: :service do
  describe '.sequence_after' do
    it 'appends the holiday lessons after the board' do
      expect(described_class.sequence_after([1, 2], 2)).to eq([3, 4])
    end

    it 'starts at 1 when the day has no board lesson' do
      expect(described_class.sequence_after([], 2)).to eq([1, 2])
    end
  end

  describe '.covered?' do
    it 'is covered when the makeup numbers were saved' do
      expect(described_class.covered?(
        board_numbers: [1, 2],
        lesson_count: 2,
        recorded_numbers: [1, 2, 3, 4],
        school_day: true
      )).to eq(true)
    end

    it 'stays open when only the regular lessons were saved' do
      expect(described_class.covered?(
        board_numbers: [1, 2],
        lesson_count: 2,
        recorded_numbers: [1, 2],
        school_day: true
      )).to eq(false)
    end

    it 'does not decide a school day whose board could not be read' do
      expect(described_class.covered?(
        board_numbers: [],
        lesson_count: 2,
        recorded_numbers: [1, 2],
        school_day: true
      )).to be_nil
    end
  end

  describe '#selectable_numbers' do
    let(:classroom) { instance_double(Classroom, id: 1, unity_id: 2, period: 1) }
    let(:planner) do
      described_class.new(classroom: classroom, discipline_id: 9, date: Date.new(2025, 10, 11))
    end

    before do
      allow(planner).to receive(:holiday_lesson_count).and_return(2)
      allow(GeneralConfiguration).to receive(:allow_extra_activity_on_content_records?).and_return(false)
    end

    it 'keeps the board lessons selected and leaves the makeup numbers to the user' do
      expect(planner.selectable_numbers([1, 2])).to eq([1, 2])
      expect(planner.choose_class_numbers?).to eq(true)
    end

    it 'does not invent lessons when the discipline has no class that day' do
      expect(planner.selectable_numbers([])).to eq([])
    end

    it 'asks for a choice when only the extra activity is available' do
      allow(planner).to receive(:holiday_lesson_count).and_return(0)
      allow(GeneralConfiguration).to receive(:allow_extra_activity_on_content_records?).and_return(true)

      expect(planner.choose_class_numbers?).to eq(true)
    end
  end

  describe '.makeup_recorded?' do
    let(:classroom) { instance_double(Classroom, id: 1, unity_id: 2) }
    let(:planner) { instance_double(described_class, holiday_lesson_count: 2, board_numbers_on: [1, 2]) }

    before do
      allow(described_class).to receive(:new).and_return(planner)
    end

    it 'does not close the makeup when the same shift saved the board lessons as makeup' do
      allow(planner).to receive(:frequency_rows_on).and_return([[1, 'makeup', 1], [2, 'makeup', 1]])
      allow(planner).to receive(:board_numbers_on).with(Date.new(2025, 10, 11), period: 1).and_return([1, 2])
      allow(planner).to receive(:board_numbers_on).with(Date.new(2025, 10, 11)).and_return([1, 2])

      expect(described_class.makeup_recorded?(
        classroom: classroom,
        discipline_id: 9,
        date: Date.new(2025, 10, 11),
        recorded_numbers: [1, 2],
        school_day: true
      )).to eq(false)
    end

    it 'closes the makeup when another shift reused classes 1 and 2' do
      allow(planner).to receive(:frequency_rows_on).and_return([[1, 'makeup', 2], [2, 'makeup', 2]])
      allow(planner).to receive(:board_numbers_on).with(Date.new(2025, 10, 11), period: 2).and_return([])
      allow(planner).to receive(:board_numbers_on).with(Date.new(2025, 10, 11)).and_return([1, 2])

      expect(described_class.makeup_recorded?(
        classroom: classroom,
        discipline_id: 9,
        date: Date.new(2025, 10, 11),
        recorded_numbers: [1, 2],
        school_day: true
      )).to eq(true)
    end

    it 'stays open when classes 1 and 2 are the regular lesson' do
      allow(planner).to receive(:frequency_rows_on).and_return([[1, nil], [2, nil]])

      expect(described_class.makeup_recorded?(
        classroom: classroom,
        discipline_id: 9,
        date: Date.new(2025, 10, 11),
        recorded_numbers: [1, 2],
        school_day: true
      )).to eq(false)
    end

    it 'ignores the extra activity' do
      allow(planner).to receive(:frequency_rows_on).and_return([[1, 'extra_activity'], [2, 'extra_activity']])

      expect(described_class.makeup_recorded?(
        classroom: classroom,
        discipline_id: 9,
        date: Date.new(2025, 10, 11),
        recorded_numbers: [1, 2],
        school_day: true
      )).to eq(false)
    end
  end
end
