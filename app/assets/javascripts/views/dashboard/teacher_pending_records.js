$(function(){
  "use strict";

  var flashMessages = new FlashMessages();
  var $container = $('#teacher-pending-records-container');
  var steps = [];
  var makeupLabel = 'reposição';
  var regularClassLabel = 'aula normal';
  var hasLessonsBoard = true;
  var pendingNotesRequestId = 0;

  function formatPendingDates(dates) {
    if (!dates || dates.length === 0) {
      return 'Nenhuma';
    }

    var items = _.map(dates, parsePendingLabel);
    var classes = _.filter(items, function (item) { return item.kind === 'class'; });
    var makeups = _.filter(items, function (item) { return item.kind === 'makeup'; });
    var years = [];

    _.each(items, function (item) {
      if (item.year && years.indexOf(item.year) === -1) {
        years.push(item.year);
      }
    });

    var panelYear = years.length === 1 ? years[0] : null;
    var html = '<div class="pending-dates">';

    if (classes.length) {
      html += renderPendingDateGroup('class', classes, panelYear);
    }

    if (makeups.length) {
      html += renderPendingDateGroup('makeup', makeups, panelYear);
    }

    html += '</div>';
    return html;
  }

  function parsePendingLabel(label) {
    var text = String(label || '');
    var groupMarker = ' (' + makeupLabel + ' de ';
    var groupIndex = text.indexOf(groupMarker);

    if (groupIndex !== -1 && text.charAt(text.length - 1) === ')') {
      var groupedDates = text.slice(0, groupIndex);
      return {
        kind: 'makeup',
        datesText: groupedDates,
        reason: text.slice(groupIndex + groupMarker.length, -1),
        year: firstPendingYear(groupedDates)
      };
    }

    var regularSuffix = ' (' + regularClassLabel + ')';
    if (text.slice(-regularSuffix.length) === regularSuffix) {
      var regularDate = text.slice(0, -regularSuffix.length);
      return { kind: 'class', datesText: regularDate, year: firstPendingYear(regularDate) };
    }

    var makeupSuffix = ' (' + makeupLabel + ')';
    if (text.slice(-makeupSuffix.length) === makeupSuffix) {
      var makeupDate = text.slice(0, -makeupSuffix.length);
      return { kind: 'makeup', datesText: makeupDate, year: firstPendingYear(makeupDate) };
    }

    return { kind: 'class', datesText: text, year: firstPendingYear(text) };
  }

  function firstPendingYear(text) {
    var match = String(text).match(/(\d{2})\/(\d{2})\/(\d{4})/);
    return match ? match[3] : null;
  }

  function shortenPendingToken(token, panelYear) {
    var value = String(token).trim();
    var parts = value.split('/');

    if (parts.length === 3 && panelYear && parts[2] === panelYear) {
      return parts[0] + '/' + parts[1];
    }

    return value;
  }

  function shortenPendingDates(text, panelYear) {
    return String(text).split(' ou ').map(function (part) {
      return shortenPendingToken(part, panelYear);
    }).join(' ou ');
  }

  function pendingGroupTitle(kind, count) {
    if (kind === 'makeup') {
      return count === 1 ? 'Reposição' : 'Reposições';
    }

    return '';
  }

  function renderPendingDateGroup(kind, items, panelYear) {
    var isMakeup = kind === 'makeup';
    var html = '<div class="pending-dates__group">';

    html += '<div class="pending-dates__heading">' +
      '<span>' + pendingGroupTitle(kind, items.length) + '</span>' +
    '</div>';

    if (isMakeup) {
      html += '<ul class="pending-dates__makeups">';
      _.each(items, function (item) {
        html += '<li class="pending-dates__makeup">' +
          '<span class="pending-dates__chip">' + _.escape(shortenPendingDates(item.datesText, panelYear)) + '</span>';
        if (item.reason) {
          html += '<span class="pending-dates__reason">reposição de ' +
            _.escape(shortenPendingToken(item.reason, panelYear)) +
          '</span>';
        }
        html += '</li>';
      });
      html += '</ul>';
    } else {
      html += '<div class="pending-dates__chips">';
      _.each(items, function (item) {
        html += '<span class="pending-dates__chip">' +
          _.escape(shortenPendingDates(item.datesText, panelYear)) +
        '</span>';
      });
      html += '</div>';
    }

    html += '</div>';
    return html;
  }

  function fetchSteps() {
    $.ajax({
      beforeSend: function () {
        $container.html('<div class="text-center"><i class="fa fa-spinner fa-spin"></i> Carregando...</div>');
      },
      url: Routes.dashboard_teacher_pending_records_pt_br_path({
        format: 'json'
      }),
      success: handleFetchStepsSuccess,
      error: handleFetchTeacherPendingRecordsError
    });
  }

  function handleFetchStepsSuccess(data) {
    steps = data.steps || [];
    hasLessonsBoard = data.has_lessons_board !== false;

    if(steps.length === 0){
      $container.html('<div class="alert alert-info">Nenhuma etapa encontrada.</div>');
      return;
    }

    var today = new Date();
    today.setHours(0, 0, 0, 0);

    var currentStep = null;
    _.each(steps, function(step) {
      var startDate = parseStepDate(step.start_at_iso);
      var endDate = parseStepDate(step.end_at_iso);

      if (today >= startDate && today <= endDate) {
        currentStep = step;
        return false;
      }
    });

    var stepsHtml = '<div class="pending-steps-selector form-group">' +
      '<div class="pending-steps-list" role="listbox" aria-label="Etapas"></div>' +
      '<div class="pending-step-detail" aria-live="polite"></div>' +
      '</div>' +
      '<div id="step-data-container"></div>';

    $container.html(stepsHtml);

    var $stepsList = $container.find('.pending-steps-list');

    _.each(steps, function(step) {
      var isCurrent = currentStep && String(currentStep.id) === String(step.id);
      var isFuture = isFutureStep(step, today);
      var fullName = stepFullName(step);
      var compactLabel = stepCompactLabel(step);
      var datesLabel = (step.start_at || '') + ' a ' + (step.end_at || '');
      var badgeHtml = '';

      if (isCurrent) {
        badgeHtml = '<span class="pending-step-btn__badge">Atual</span>';
      } else if (isFuture) {
        badgeHtml = '<span class="pending-step-btn__badge pending-step-btn__badge--future">Não iniciado</span>';
      }

      var $button = $('<button type="button" class="pending-step-btn" role="option" aria-selected="false"></button>')
        .attr('data-step-id', step.id)
        .attr('aria-label', isFuture ? fullName + ' (não iniciado)' : fullName)
        .toggleClass('is-current', isCurrent)
        .toggleClass('is-disabled', isFuture)
        .prop('disabled', isFuture)
        .attr('aria-disabled', isFuture ? 'true' : 'false')
        .attr('title', isFuture ? 'Etapa ainda não iniciada. Disponível a partir de ' + (step.start_at || '') + '.' : null)
        .html(
          '<span class="pending-step-btn__compact">' + _.escape(compactLabel) + '</span>' +
          '<span class="pending-step-btn__desktop">' +
            '<span class="pending-step-btn__header">' +
              '<span class="pending-step-btn__name">' + _.escape(fullName) + '</span>' +
              badgeHtml +
            '</span>' +
            '<span class="pending-step-btn__dates">' + _.escape(datesLabel) + '</span>' +
          '</span>'
        );

      $stepsList.append($button);
    });

    $stepsList.on('click', '.pending-step-btn:not(:disabled)', function() {
      selectStep($(this).data('step-id'));
    });

    var startedSteps = _.filter(steps, function(step) {
      return !isFutureStep(step, today);
    });
    var stepToSelect = currentStep || _.last(startedSteps);

    if (stepToSelect) {
      selectStep(stepToSelect.id);
    } else {
      $('#step-data-container').html(
        '<div class="alert alert-info">Nenhuma etapa iniciada ainda.</div>'
      );
    }
  }

  function parseStepDate(isoDate) {
    var parts = String(isoDate || '').split('-');
    var year = parseInt(parts[0], 10);
    var month = parseInt(parts[1], 10) - 1;
    var day = parseInt(parts[2], 10);
    var date = new Date(year, month, day);
    date.setHours(0, 0, 0, 0);
    return date;
  }

  function isFutureStep(step, today) {
    return parseStepDate(step.start_at_iso) > today;
  }

  function stepFullName(step) {
    var name = step.name || '';
    var withoutDates = name.replace(/\s*\([^)]*\)\s*$/, '').trim();

    if (withoutDates) {
      return withoutDates;
    }

    if (step.step_number) {
      return step.step_number + 'ª etapa';
    }

    return name;
  }

  function stepCompactLabel(step) {
    var fullName = stepFullName(step);
    var match = fullName.match(/^(\d+)\s*[ºª°]?\s*(.+)$/i);

    if (match) {
      var number = match[1];
      var type = match[2].trim();
      var compactType = type
        .replace(/^bimestre$/i, 'Bim')
        .replace(/^trimestre$/i, 'Tri')
        .replace(/^semestre$/i, 'Sem')
        .replace(/^unidade$/i, 'Uni')
        .replace(/^etapa$/i, 'Eta');

      if (compactType !== type || /^(Bim|Tri|Sem|Uni|Eta)$/i.test(compactType)) {
        return number + 'º ' + compactType;
      }

      return number + 'º ' + type.substring(0, 5);
    }

    if (step.step_number) {
      return step.step_number + 'º';
    }

    return fullName;
  }

  function stepTypeLabel(step) {
    var fullName = stepFullName(step);
    var match = fullName.match(/^\d+\s*[ºª°]?\s*(.+)$/i);

    if (match) {
      return match[1].trim().toLowerCase();
    }

    return 'etapa';
  }

  function selectStep(stepId) {
    var today = new Date();
    today.setHours(0, 0, 0, 0);

    var selectedStep = _.find(steps, function(step) {
      return String(step.id) === String(stepId);
    });

    if (selectedStep && isFutureStep(selectedStep, today)) {
      return;
    }

    var $buttons = $container.find('.pending-step-btn');

    $buttons.each(function() {
      var $btn = $(this);
      var isActive = String($btn.data('step-id')) === String(stepId);
      $btn.toggleClass('is-active', isActive).attr('aria-selected', isActive ? 'true' : 'false');
    });

    if (stepId) {
      fetchStepData(stepId);
    } else {
      $('#step-data-container').html('');
    }
  }

  function fetchStepData(stepId) {
    var $stepContainer = $('#step-data-container');
    pendingNotesRequestId += 1;
    
    $.ajax({
      beforeSend: function () {
        $stepContainer.html('<div class="text-center"><i class="fa fa-spinner fa-spin"></i> Carregando...</div>');
      },
      url: Routes.dashboard_teacher_pending_records_pt_br_path({
        format: 'json',
        step_id: stepId
      }),
      success: function(data) {
        handleFetchStepDataSuccess(data.step_data);
      },
      error: handleFetchTeacherPendingRecordsError
    });
  }

  function notInLessonsBoardMessage() {
    return 'Esta disciplina não está no quadro de aulas. Solicite à coordenação da escola para adicioná-la.';
  }

  function notInLessonsBoardHtml() {
    var message = _.escape(notInLessonsBoardMessage());

    return '<button type="button" class="btn not-in-lessons-board-label" title="' + message + '" aria-label="' + message + '">' +
      '<i class="fa fa-exclamation-triangle" aria-hidden="true"></i>' +
    '</button>';
  }

  function notesNotRequiredMessage() {
    return 'Este componente é desconsiderado na aprovação/reprovação dos alunos. Consulte a coordenação da escola/SEMED para verificar se é necessário realizar o lançamento de notas.';
  }

  function showOptionalDisciplineNoteMessage(stepData) {
    return !stepData || stepData.show_optional_discipline_note_message !== false;
  }

  function notesNotRequiredHtml() {
    var message = _.escape(notesNotRequiredMessage());

    return '<button type="button" class="btn notes-not-required-label" title="' + message + '" aria-label="' + message + '">' +
      '<i class="fa fa-info-circle" aria-hidden="true"></i>' +
    '</button>';
  }

  function bindNotInLessonsBoardTooltips($scope) {
    $scope.find('.not-in-lessons-board-label, .notes-not-required-label').tooltip({
      trigger: 'hover focus',
      placement: 'top',
      container: 'body'
    });
  }

  function destroyTooltips($scope, selector) {
    $scope.find(selector).each(function() {
      if ($(this).data('bs.tooltip')) {
        $(this).tooltip('destroy');
      }
    });
  }

  function bindFinalRecoveryWaitingStepsTooltips($scope) {
    $scope.find('.final-recovery-waiting-steps').tooltip({
      trigger: 'click',
      placement: 'top',
      container: 'body'
    }).on('click', function(event) {
      event.preventDefault();
      event.stopPropagation();
    });
  }

  $(document).on('click', function(event) {
    if ($(event.target).closest('.final-recovery-waiting-steps, .tooltip').length) {
      return;
    }

    destroyTooltips($(document), '.final-recovery-waiting-steps');
  });

  function renderPendingDatesButton(count, type, recordId, recordIndex, iconClass) {
    if (count > 0) {
      return '<button type="button" class="btn toggle-dates" style="background-color: #ff9800' + (type === 'content' ? '' : ' !important') + '; color: white; border: none; cursor: pointer; border-radius: 20px; padding: 6px 15px;" data-target="#' + type + '-' + recordId + '" data-record-index="' + recordIndex + '">' +
        '<i class="fa ' + iconClass + '" style="margin-right: 5px;"></i>' +
        count + ' datas' +
      '</button>';
    }

    return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; color: green; font-size: 30px;" title="Tudo certo com ' + (type === 'freq' ? 'a frequência nessa disciplina' : 'o conteúdo nessa disciplina') + ' na etapa selecionada.">' +
      '<i class="fa fa-check-circle"' + (type === 'content' ? ' style="margin-right: 5px;"' : '') + '></i>' +
    '</span>';
  }

  function showFinalRecoveryColumn(stepData) {
    return stepData.show_final_recovery === true;
  }

  function renderFinalRecoveryHeader(stepData) {
    if (!showFinalRecoveryColumn(stepData)) {
      return '';
    }

    return '<th style="width: 170px; text-align: center;">Recuperação Final</th>';
  }

  function renderFinalRecoveryCell(record, stepData) {
    if (!showFinalRecoveryColumn(stepData)) {
      return '';
    }

    var disciplineId = record.final_recovery_discipline_id;
    if (record.notes_required === false && disciplineId && showOptionalDisciplineNoteMessage(stepData)) {
      return '<td style="text-align: center;">' + notesNotRequiredHtml() + '</td>';
    }

    if (!disciplineId) {
      return '<td style="text-align: center;">' +
        '<span title="A recuperação final é lançada por disciplina.">—</span>' +
      '</td>';
    }

    return '<td style="text-align: center;" class="final-recovery-pending-cell" data-discipline-id="' + disciplineId + '">' +
      '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default;" title="Consultando alunos em exame final...">' +
        '<i class="fa fa-spinner fa-spin"></i>' +
      '</span>' +
    '</td>';
  }

  function renderFinalRecoveryWaitingStepsBadge() {
    var message = _.escape('Aguardando cadastrar as notas de todas as etapas.');

    return '<button type="button" class="btn final-recovery-waiting-steps" style="border-radius: 20px; padding: 6px 15px; cursor: pointer; background-color: #ff9800; color: white; border: none;" title="' + message + '" aria-label="' + message + '">' +
      '<i class="fa fa-exclamation-triangle" aria-hidden="true"></i>' +
    '</button>';
  }

  function finalRecoveryRecordUrl(disciplineId) {
    return Routes.open_final_recovery_dashboard_teacher_pending_records_pt_br_path({
      discipline_id: disciplineId
    });
  }

  function renderFinalRecoveryCountBadge(count, disciplineId) {
    if (count > 0) {
      return '<a class="btn final-recovery-pending-link" href="' + finalRecoveryRecordUrl(disciplineId) + '" style="border-radius: 20px; padding: 6px 15px; cursor: pointer; background-color: #ff9800; color: white; text-decoration: none;" title="Abrir o registro de recuperação final desta disciplina.">' +
        count + ' aluno(s)' +
      '</a>';
    }

    return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; color: green; font-size: 30px;" title="Todos os alunos em exame final têm nota de recuperação lançada.">' +
      '<i class="fa fa-check-circle"></i>' +
    '</span>';
  }

  function renderFinalRecoveryErrorBadge() {
    return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; color: #8a6d3b;" title="Não foi possível consultar os alunos em exame final. Tente novamente em instantes.">' +
      '<i class="fa fa-exclamation-triangle"></i>' +
    '</span>';
  }

  function renderNotesLoadingBadge() {
    return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default;" title="Consultando alunos sem nota...">' +
      '<i class="fa fa-spinner fa-spin"></i>' +
    '</span>';
  }

  function renderNotesErrorBadge() {
    return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; color: #8a6d3b;" title="Não foi possível consultar os alunos sem nota. Tente novamente em instantes.">' +
      '<i class="fa fa-exclamation-triangle"></i>' +
    '</span>';
  }

  function notesDisciplineId(record) {
    return record.final_recovery_discipline_id || null;
  }

  function renderNotesCell(record, stepData) {
    if (record.notes_required === false && showOptionalDisciplineNoteMessage(stepData)) {
      return '<td style="text-align: center;">' + notesNotRequiredHtml() + '</td>';
    }

    var disciplineId = notesDisciplineId(record);
    if (!disciplineId) {
      return '<td style="text-align: center;">' + renderStudentsWithoutNoteBadge(record, stepData) + '</td>';
    }

    return '<td style="text-align: center;" class="students-without-note-cell" data-discipline-id="' + disciplineId + '">' +
      renderNotesLoadingBadge() +
    '</td>';
  }

  function fetchNotesPending(stepData) {
    if (!stepData || stepData.has_numeric_avaliation !== true) {
      return;
    }

    var $cells = $('#step-data-container .students-without-note-cell');
    if ($cells.length === 0) {
      return;
    }

    var disciplineIds = [];
    $cells.each(function() {
      var disciplineId = $(this).data('discipline-id');
      if (disciplineId) {
        disciplineIds.push(disciplineId);
      }
    });

    var requestId = pendingNotesRequestId;

    $.ajax({
      url: Routes.notes_dashboard_teacher_pending_records_pt_br_path({
        format: 'json',
        step_id: stepData.step_id,
        discipline_ids: disciplineIds.join(',')
      }),
      success: function(data) {
        if (requestId !== pendingNotesRequestId) {
          return;
        }

        var notes = (data && data.notes) || {};

        $cells.each(function() {
          var $cell = $(this);
          if (!$cell.closest('#step-data-container').length) {
            return;
          }

          var disciplineId = String($cell.data('discipline-id'));
          var note = notes[disciplineId];

          if (!note) {
            $cell.html(renderNotesErrorBadge());
            return;
          }

          $cell.html(renderStudentsWithoutNoteBadge({
            discipline_id: disciplineId,
            students_without_note_count: note.students_without_note_count,
            students_without_note_from_classroom_total: note.students_without_note_from_classroom_total,
            students_without_note_status: note.students_without_note_status
          }, stepData));
        });
      },
      error: function() {
        $cells.each(function() {
          $(this).html(renderNotesErrorBadge());
        });
      }
    });
  }

  function fetchFinalRecoveryPending(stepData) {
    if (!showFinalRecoveryColumn(stepData)) {
      return;
    }

    var $cells = $('#step-data-container .final-recovery-pending-cell');
    if ($cells.length === 0) {
      return;
    }

    var disciplineIds = [];
    $cells.each(function() {
      var disciplineId = $(this).data('discipline-id');
      if (disciplineId) {
        disciplineIds.push(disciplineId);
      }
    });

    $.ajax({
      url: Routes.final_recovery_dashboard_teacher_pending_records_pt_br_path({
        format: 'json',
        step_id: stepData.step_id,
        discipline_ids: disciplineIds.join(',')
      }),
      success: function(data) {
        var counts = (data && data.counts) || {};
        var errors = (data && data.errors) || {};
        var waitingStepNotes = (data && data.waiting_step_notes) || {};

        $cells.each(function() {
          var $cell = $(this);
          var disciplineId = String($cell.data('discipline-id'));

          if (waitingStepNotes[disciplineId]) {
            $cell.html(renderFinalRecoveryWaitingStepsBadge());
            return;
          }

          if (errors[disciplineId]) {
            $cell.html(renderFinalRecoveryErrorBadge());
            return;
          }

          var count = counts[disciplineId];
          if (count === undefined || count === null) {
            $cell.html(renderFinalRecoveryErrorBadge());
            return;
          }

          $cell.html(renderFinalRecoveryCountBadge(parseInt(count, 10) || 0, disciplineId));
        });

        bindFinalRecoveryWaitingStepsTooltips($('#step-data-container'));
      },
      error: function() {
        $cells.each(function() {
          $(this).html(renderFinalRecoveryErrorBadge());
        });
      }
    });
  }

  function notesLaunchUrl(stepId, disciplineId) {
    return Routes.open_notes_dashboard_teacher_pending_records_pt_br_path({
      step_id: stepId,
      discipline_id: disciplineId
    });
  }

  function renderStudentsWithoutNoteLink(label, color, title, stepData, record, extraStyle) {
    var disciplineId = record.discipline_id;
    var stepId = stepData && stepData.step_id;

    if (!disciplineId || !stepId) {
      return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; background-color: ' + color + '; color: white;' + (extraStyle || '') + '" title="' + title + '">' +
        label +
      '</span>';
    }

    return '<a class="btn students-without-note-link" href="' + notesLaunchUrl(stepId, disciplineId) + '" style="border-radius: 20px; padding: 6px 15px; cursor: pointer; background-color: ' + color + '; color: white; text-decoration: none;' + (extraStyle || '') + '" title="' + title + '">' +
      label +
    '</a>';
  }

  function renderStudentsWithoutNoteBadge(record, stepData) {
    var count = record.students_without_note_count || 0;
    var status = record.students_without_note_status;

    if (!status) {
      if (record.students_without_note_from_classroom_total === true) {
        status = 'not_started';
      } else if (count > 0) {
        status = 'partial';
      } else {
        status = 'complete';
      }
    }

    if (status === 'partial') {
      return renderStudentsWithoutNoteLink(
        'Parcial · ' + count + ' aluno(s)',
        '#ff9800',
        'Abrir o lançamento de notas desta disciplina na etapa selecionada.',
        stepData,
        record,
        ' white-space: normal; line-height: 1.3;'
      );
    }

    if (status === 'not_started') {
      return renderStudentsWithoutNoteLink(
        'Não iniciou',
        '#757575',
        'Abrir o lançamento de notas desta disciplina na etapa selecionada.',
        stepData,
        record
      );
    }

    return '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; color: green; font-size: 30px;" title="Tudo certo, sem pendências.">' +
      '<i class="fa fa-check-circle"></i>' +
    '</span>';
  }

  function handleFetchStepDataSuccess(stepData) {
    var $stepContainer = $('#step-data-container');
    
    if(!stepData || !stepData.pending_records || stepData.pending_records.length === 0){
      $stepContainer.html('<div class="alert alert-info">Ocorreu um erro ao buscar os dias pendentes-.</div>');
      return;
    }

    var showAvaliationsColumns = stepData.has_numeric_avaliation === true;
    var avaliationsHeaderHtml = showAvaliationsColumns ?
      '<th style="width: 200px; text-align: center;">Alunos sem Nota</th>' :
      '';

    var stepHtml = '<div class="pending-records-table-wrap">' +
        '<div class="table-responsive">' +
          '<table class="table table-bordered table-only-inner-bordered table-striped table-hover pending-records-table">' +
            '<thead>' +
              '<tr>' +
                '<th>Disciplina</th>' +
                '<th style="width: 200px; text-align: center;">Frequências Pendentes</th>' +
                '<th style="width: 200px; text-align: center;">Conteúdos Pendentes</th>' +
                avaliationsHeaderHtml +
                renderFinalRecoveryHeader(stepData) +
              '</tr>' +
            '</thead>' +
            '<tbody>';

    // Frequência geral das disciplinas que estão no quadro: uma célula agrupada.
    // Fora do quadro, o aviso vale também na frequência geral, uma célula por linha.
    var recordIndex = 0;
    _.each(stepData.pending_records, function(record) {
      var recordId = 'record-' + stepData.step_id + '-' + recordIndex;
      var isGeneralFrequency = record.frequency_by_discipline !== true;
      var notInLessonsBoard = !hasLessonsBoard || record.in_lessons_board === false;

      var avaliationsColumnsHtml = '';

      if (showAvaliationsColumns) {
        avaliationsColumnsHtml = renderNotesCell(record, stepData);
      }

      // Conteúdos: laranja quando há pendências; verde quando está ok (0 datas)
      var contentButton = notInLessonsBoard ?
        notInLessonsBoardHtml() :
        renderPendingDatesButton(record.pending_content_count, 'cont', recordId, recordIndex, 'fa-file-text');

      var frequencyCell = '';
      if (notInLessonsBoard) {
        frequencyCell = '<td style="text-align: center;">' +
          '<div>' + notInLessonsBoardHtml() + '</div>' +
        '</td>';
      } else if (isGeneralFrequency) {
        var previous = recordIndex > 0 ? stepData.pending_records[recordIndex - 1] : null;
        var previousSharesFrequency = previous &&
          previous.frequency_by_discipline !== true &&
          hasLessonsBoard &&
          previous.in_lessons_board !== false;

        if (!previousSharesFrequency) {
          var groupCount = 1;
          var nextIndex = recordIndex + 1;
          while (nextIndex < stepData.pending_records.length) {
            var nextRecord = stepData.pending_records[nextIndex];
            if (nextRecord.frequency_by_discipline === true || !hasLessonsBoard || nextRecord.in_lessons_board === false) {
              break;
            }
            groupCount++;
            nextIndex++;
          }

          var mergedFreqId = 'freq-merged-' + stepData.step_id + '-' + recordIndex;
          var frequencyButton = record.pending_frequency_count > 0 ?
            '<button type="button" class="btn toggle-dates toggle-dates-merged-freq" style="background-color: #ff9800 !important; border-color: #ff9800 !important; color: white !important; border: none; cursor: pointer; border-radius: 20px; padding: 6px 15px;" data-target="#' + mergedFreqId + '" data-record-index="' + recordIndex + '">' +
              '<i class="fa fa-calendar" style="margin-right: 5px;"></i>' +
              record.pending_frequency_count + ' datas' +
            '</button>' :
            '<span class="btn" style="border-radius: 20px; padding: 6px 15px; cursor: default; color: green; font-size: 30px;" title="Tudo certo com a frequência nessa etapa.">' +
              '<i class="fa fa-check-circle"></i>' +
            '</span>';

          frequencyCell = '<td rowspan="' + groupCount + '" style="text-align: center; vertical-align: middle;">' +
            '<div>' + frequencyButton + '</div>' +
            '<div id="' + mergedFreqId + '" class="dates-container" style="display: none; margin-top: 10px; padding: 10px; background-color: #f5f5f5; border-radius: 4px; text-align: left;">' +
              '<div class="loading-dates"><i class="fa fa-spinner fa-spin"></i> Carregando datas...</div>' +
            '</div>' +
          '</td>';
        }
      } else {
        frequencyCell = '<td style="text-align: center;">' +
          '<div>' + renderPendingDatesButton(record.pending_frequency_count, 'freq', recordId, recordIndex, 'fa-calendar') + '</div>' +
          '<div id="freq-' + recordId + '" class="dates-container" style="display: none; margin-top: 10px; padding: 10px; background-color: #f5f5f5; border-radius: 4px; text-align: left;">' +
            '<div class="loading-dates"><i class="fa fa-spinner fa-spin"></i> Carregando datas...</div>' +
          '</div>' +
        '</td>';
      }

      stepHtml += '<tr>' +
        '<td><strong>' + record.discipline + '</strong></td>' +
        frequencyCell +
        '<td style="text-align: center;">' +
          '<div>' + contentButton + '</div>' +
          '<div id="cont-' + recordId + '" class="dates-container" style="display: none; margin-top: 10px; padding: 10px; background-color: #f5f5f5; border-radius: 4px; text-align: left;">' +
            '<div class="loading-dates"><i class="fa fa-spinner fa-spin"></i> Carregando datas...</div>' +
          '</div>' +
        '</td>' +
        avaliationsColumnsHtml +
        renderFinalRecoveryCell(record, stepData) +
        '</tr>';

      recordIndex++;
    });

    stepHtml += '</tbody>' +
          '</table>' +
        '</div>' +
      '</div>';

    destroyTooltips($stepContainer, '.not-in-lessons-board-label, .notes-not-required-label');
    destroyTooltips($(document), '.final-recovery-waiting-steps');
    $stepContainer.html(stepHtml);
    bindNotInLessonsBoardTooltips($stepContainer);
    fetchNotesPending(stepData);
    fetchFinalRecoveryPending(stepData);

    // Adicionar event listeners para os ícones de lupa
    $stepContainer.find('.toggle-dates').on('click', function(e) {
      e.preventDefault();
      e.stopPropagation();
      var targetId = $(this).data('target');
      var $target = $(targetId);
      
      // Se já está visível, apenas fecha
      if($target.is(':visible')) {
        $target.slideUp();
        return;
      }
      
      // Fechar todos os outros containers de datas
      $stepContainer.find('.dates-container').not($target).slideUp();
      
      // Se o container não tem dados carregados, usar datas já na resposta ou buscar via AJAX
      if($target.find('.loading-dates').length > 0 || $target.text().trim() === '' || $target.text().indexOf('Carregando') !== -1) {
        var recordIndex = $(this).data('record-index');
        if (recordIndex === undefined) {
          var recordId = targetId.replace('#freq-', '').replace('#cont-', '');
          var parts = recordId.split('-');
          var parsedIndex = parseInt(parts[parts.length - 1], 10);
          if (recordId.indexOf('merged') !== -1) {
            recordIndex = parts.length > 2 && !isNaN(parsedIndex) ? parsedIndex : 0;
          } else {
            recordIndex = parsedIndex;
          }
        }
        var record = stepData.pending_records[recordIndex];
        var isFrequency = targetId.indexOf('freq-') !== -1;

        // Datas já vieram na resposta inicial: exibir na hora (sem nova requisição)
        var datesFromRecord = isFrequency ? record.pending_frequency_dates : record.pending_content_dates;
        if (datesFromRecord !== undefined && Array.isArray(datesFromRecord)) {
          $target.html(
            datesFromRecord.length > 0 ? formatPendingDates(datesFromRecord) : 'Nenhuma'
          ).slideDown();
          return;
        }

        // Fallback: buscar datas via AJAX (respostas antigas ou dados não incluídos)
        $target.html('<div class="loading-dates"><i class="fa fa-spinner fa-spin"></i> Carregando datas...</div>').slideDown();
        var idParam = record.knowledge_area_id ?
          { knowledge_area_id: record.knowledge_area_id } :
          { discipline_id: record.discipline_id };
        $.ajax({
          url: Routes.dates_dashboard_teacher_pending_records_pt_br_path(
            Object.assign({
              format: 'json',
              step_id: stepData.step_id
            }, idParam)
          ),
          success: function(data) {
            var dates = isFrequency ? data.pending_frequency_dates : data.pending_content_dates;
            $target.html(
              dates.length > 0 ? formatPendingDates(dates) : 'Nenhuma'
            );
          },
          error: function() {
            $target.html('<div class="alert alert-danger">Erro ao carregar datas.</div>');
          }
        });
      } else {
        // Toggle do container atual (já tem dados)
        $target.slideToggle();
      }
    });
  }

  function handleFetchTeacherPendingRecordsError() {
    $container.html('<div class="alert alert-danger">Ocorreu um erro ao buscar os dias pendentes.</div>');
    flashMessages.error('Ocorreu um erro ao buscar os dias pendentes.');
  }

  fetchSteps();
});

